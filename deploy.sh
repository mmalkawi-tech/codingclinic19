#!/bin/bash
# Moath Malkawi - Assignment 19 Deployment Script
# CloudFormation Nested Stacks: Network → Security → Compute

set -e

STACK_NAME="moath-malkawi-main-infrastructure"
BUCKET_NAME="moath-malkawi-cfn-templates-$(aws sts get-caller-identity --query Account --output text)"
REGION="us-east-1"
OWNER="Moath-Malkawi"

# ─────────────────────────────────────────────
# STEP 1: Upload nested templates to S3
# ─────────────────────────────────────────────
echo "==> Creating S3 bucket for templates..."
aws s3 mb s3://$BUCKET_NAME --region $REGION 2>/dev/null || echo "Bucket already exists."

echo "==> Uploading nested stack templates..."
aws s3 cp network-stack.yaml  s3://$BUCKET_NAME/network-stack.yaml
aws s3 cp security-stack.yaml s3://$BUCKET_NAME/security-stack.yaml
aws s3 cp compute-stack.yaml  s3://$BUCKET_NAME/compute-stack.yaml
echo "Templates uploaded to s3://$BUCKET_NAME"

# ─────────────────────────────────────────────
# STEP 2: Deploy DEV stack
# ─────────────────────────────────────────────
echo ""
echo "==> Deploying DEV stack (t2.micro, 1 instance)..."
aws cloudformation create-stack \
  --stack-name $STACK_NAME \
  --template-body file://main-infrastructure.yaml \
  --parameters \
      ParameterKey=Environment,ParameterValue=dev \
      ParameterKey=TemplatesBucketName,ParameterValue=$BUCKET_NAME \
      ParameterKey=Owner,ParameterValue=$OWNER \
  --capabilities CAPABILITY_IAM \
  --on-failure ROLLBACK \
  --region $REGION

echo "==> Waiting for DEV stack to complete..."
aws cloudformation wait stack-create-complete \
  --stack-name $STACK_NAME \
  --region $REGION

echo "==> DEV Stack outputs:"
aws cloudformation describe-stacks \
  --stack-name $STACK_NAME \
  --query 'Stacks[0].Outputs' \
  --output table \
  --region $REGION

# ─────────────────────────────────────────────
# STEP 3: Update stack — change to PROD
# (t3.medium, 2 instances — tests stack update without replacing network)
# ─────────────────────────────────────────────
echo ""
echo "==> Updating stack to PROD (t3.medium, 2 instances)..."

# Get the CPU alarm ARN for rollback trigger from current stack outputs
ALARM_ARN=$(aws cloudformation describe-stacks \
  --stack-name $STACK_NAME \
  --query "Stacks[0].Outputs[?OutputKey=='HighCPUAlarmArn'].OutputValue" \
  --output text \
  --region $REGION)

aws cloudformation update-stack \
  --stack-name $STACK_NAME \
  --template-body file://main-infrastructure.yaml \
  --parameters \
      ParameterKey=Environment,ParameterValue=prod \
      ParameterKey=TemplatesBucketName,ParameterValue=$BUCKET_NAME \
      ParameterKey=Owner,ParameterValue=$OWNER \
  --capabilities CAPABILITY_IAM \
  --rollback-configuration "RollbackTriggers=[{Arn=$ALARM_ARN,Type=AWS::CloudWatch::Alarm}],MonitoringTimeInMinutes=5" \
  --region $REGION

echo "==> Waiting for PROD update to complete..."
aws cloudformation wait stack-update-complete \
  --stack-name $STACK_NAME \
  --region $REGION

echo "==> PROD Stack outputs:"
aws cloudformation describe-stacks \
  --stack-name $STACK_NAME \
  --query 'Stacks[0].Outputs' \
  --output table \
  --region $REGION

# ─────────────────────────────────────────────
# STEP 4: Test deliberate failure + rollback
# Passing an invalid instance type to trigger a failure and verify rollback
# ─────────────────────────────────────────────
echo ""
echo "==> Testing deliberate failure (invalid instance type — should rollback)..."

# Re-upload a broken compute template that references a bad instance type
# The stack update will fail and CloudFormation will rollback automatically
aws cloudformation update-stack \
  --stack-name $STACK_NAME \
  --template-body file://main-infrastructure.yaml \
  --parameters \
      ParameterKey=Environment,ParameterValue=prod \
      ParameterKey=TemplatesBucketName,ParameterValue=$BUCKET_NAME \
      ParameterKey=Owner,ParameterValue=$OWNER \
  --capabilities CAPABILITY_IAM \
  --region $REGION \
  --tags Key=TestRollback,Value=true || true

# Force a failure by directly updating compute with a bad instance type
aws cloudformation update-stack \
  --stack-name $STACK_NAME \
  --template-body file://main-infrastructure.yaml \
  --parameters \
      ParameterKey=Environment,ParameterValue=dev \
      ParameterKey=TemplatesBucketName,ParameterValue=INVALID-BUCKET-THAT-DOES-NOT-EXIST \
      ParameterKey=Owner,ParameterValue=$OWNER \
  --capabilities CAPABILITY_IAM \
  --region $REGION 2>/dev/null || echo "Update submitted — expecting rollback due to bad template URL."

echo "==> Waiting to observe rollback (stack will revert to last good state)..."
aws cloudformation wait stack-rollback-complete \
  --stack-name $STACK_NAME \
  --region $REGION 2>/dev/null || \
aws cloudformation wait stack-update-rollback-complete \
  --stack-name $STACK_NAME \
  --region $REGION

echo "==> Rollback complete. Verifying stack is back to PROD state:"
aws cloudformation describe-stacks \
  --stack-name $STACK_NAME \
  --query 'Stacks[0].{Status:StackStatus,Environment:Parameters[?ParameterKey==`Environment`].ParameterValue|[0]}' \
  --output table \
  --region $REGION

# ─────────────────────────────────────────────
# STEP 5: (Optional) Cleanup
# ─────────────────────────────────────────────
echo ""
echo "==> To delete all resources when done:"
echo "    aws cloudformation delete-stack --stack-name $STACK_NAME --region $REGION"
echo "    aws s3 rb s3://$BUCKET_NAME --force"

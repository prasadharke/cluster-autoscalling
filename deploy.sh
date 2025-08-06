#!/bin/bash

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored output
print_status() {
    echo -e "${BLUE}$1${NC}"
}

print_success() {
    echo -e "${GREEN}✅ $1${NC}"
}

print_warning() {
    echo -e "${YELLOW}⚠️ $1${NC}"
}

print_error() {
    echo -e "${RED}❌ $1${NC}"
}

# Usage function
usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  -c, --config FILE     Configuration file to use (required)"
    echo "  -n, --name NAME       Custom function name (optional)"
    echo "  -h, --help           Show this help message"
    echo ""
    echo "Examples:"
    echo "  $0 --config configs/djibouti.env"
    echo "  $0 --config configs/staging.env --name my-custom-scheduler"
    echo ""
    echo "Available configs:"
    ls -1 configs/*.env 2>/dev/null | sed 's/^/  /' || echo "  No config files found in configs/ directory"
}

# Parse command line arguments
CONFIG_FILE=""
CUSTOM_NAME=""

while [[ $# -gt 0 ]]; do
    case $1 in
        -c|--config)
            CONFIG_FILE="$2"
            shift 2
            ;;
        -n|--name)
            CUSTOM_NAME="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            print_error "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

# Validate required arguments
if [[ -z "$CONFIG_FILE" ]]; then
    print_error "Configuration file is required"
    usage
    exit 1
fi

if [[ ! -f "$CONFIG_FILE" ]]; then
    print_error "Configuration file not found: $CONFIG_FILE"
    exit 1
fi

# Load configuration
print_status "📋 Loading configuration from $CONFIG_FILE"
source "$CONFIG_FILE"

# Validate required configuration
if [[ -z "$CLUSTER_NAME" ]] || [[ -z "$REGION" ]]; then
    print_error "CLUSTER_NAME and REGION must be set in configuration file"
    exit 1
fi

# Set function name
if [[ -n "$CUSTOM_NAME" ]]; then
    FUNCTION_NAME="$CUSTOM_NAME"
else
    FUNCTION_NAME="${CLUSTER_NAME}-cluster-scheduler"
fi

ROLE_NAME="${FUNCTION_NAME}-role"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

print_status "🚀 Starting deployment of Generic Cluster Scheduler"
print_status "   Cluster: $CLUSTER_NAME"
print_status "   Region: $REGION"
print_status "   Function: $FUNCTION_NAME"
print_status "   Timezone: $TIMEZONE_NAME (${TIMEZONE_OFFSET_HOURS}:${TIMEZONE_OFFSET_MINUTES})"

# Check if cluster exists
print_status "🔍 Verifying cluster exists"
if ! aws eks describe-cluster --name "$CLUSTER_NAME" --region "$REGION" >/dev/null 2>&1; then
    print_error "Cluster '$CLUSTER_NAME' not found in region '$REGION'"
    exit 1
fi
print_success "Cluster '$CLUSTER_NAME' found"

# Create IAM policy document
print_status "📄 Creating IAM policy document"
cat > lambda-execution-policy.json << EOF
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Effect": "Allow",
            "Action": [
                "logs:CreateLogGroup",
                "logs:CreateLogStream",
                "logs:PutLogEvents"
            ],
            "Resource": "arn:aws:logs:*:*:*"
        },
        {
            "Effect": "Allow",
            "Action": [
                "eks:DescribeCluster",
                "eks:ListNodegroups",
                "eks:DescribeNodegroup",
                "eks:UpdateNodegroupConfig"
            ],
            "Resource": [
                "arn:aws:eks:${REGION}:${ACCOUNT_ID}:cluster/${CLUSTER_NAME}",
                "arn:aws:eks:${REGION}:${ACCOUNT_ID}:nodegroup/${CLUSTER_NAME}/*/*"
            ]
        }
    ]
}
EOF

# Create trust policy
cat > lambda-trust-policy.json << EOF
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Effect": "Allow",
            "Principal": {
                "Service": "lambda.amazonaws.com"
            },
            "Action": "sts:AssumeRole"
        }
    ]
}
EOF

# Create or update IAM Role
print_status "🔐 Creating/updating IAM role: $ROLE_NAME"
aws iam create-role \
    --role-name "$ROLE_NAME" \
    --assume-role-policy-document file://lambda-trust-policy.json \
    --region "$REGION" 2>/dev/null || print_warning "Role might already exist, continuing..."

aws iam put-role-policy \
    --role-name "$ROLE_NAME" \
    --policy-name "${ROLE_NAME}-policy" \
    --policy-document file://lambda-execution-policy.json \
    --region "$REGION"

print_status "⏳ Waiting for IAM role to be ready..."
sleep 10

# Create deployment package
print_status "📦 Creating Lambda deployment package"
zip -r lambda-function.zip lambda_function.py

# Create environment variables for Lambda
ENV_VARS=""
while IFS='=' read -r key value; do
    [[ "$key" =~ ^#.*$ ]] && continue  # Skip comments
    [[ -z "$key" ]] && continue        # Skip empty lines
    ENV_VARS="${ENV_VARS}${key}=${value},"
done < "$CONFIG_FILE"
ENV_VARS=$(echo "$ENV_VARS" | sed 's/,$//')  # Remove trailing comma

# Create or update Lambda function
print_status "⚡ Creating/updating Lambda function: $FUNCTION_NAME"
if aws lambda get-function --function-name "$FUNCTION_NAME" --region "$REGION" >/dev/null 2>&1; then
    print_status "Function exists, updating code and configuration..."
    aws lambda update-function-code \
        --function-name "$FUNCTION_NAME" \
        --zip-file fileb://lambda-function.zip \
        --region "$REGION"
    
    aws lambda update-function-configuration \
        --function-name "$FUNCTION_NAME" \
        --environment "Variables={$ENV_VARS}" \
        --region "$REGION"
else
    print_status "Creating new function..."
    aws lambda create-function \
        --function-name "$FUNCTION_NAME" \
        --runtime python3.9 \
        --role "arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}" \
        --handler lambda_function.lambda_handler \
        --zip-file fileb://lambda-function.zip \
        --timeout 300 \
        --memory-size 128 \
        --region "$REGION" \
        --description "Automated EKS cluster scaling for $CLUSTER_NAME cluster" \
        --environment "Variables={$ENV_VARS}"
fi

# Calculate UTC times for CloudWatch Events
# Scale up time (local to UTC)
SCALE_UP_UTC_HOUR=$((SCALE_UP_HOUR - TIMEZONE_OFFSET_HOURS))
SCALE_UP_UTC_MINUTE=$((0 - TIMEZONE_OFFSET_MINUTES))

# Handle minute adjustment
if [[ $SCALE_UP_UTC_MINUTE -lt 0 ]]; then
    SCALE_UP_UTC_MINUTE=$((60 + SCALE_UP_UTC_MINUTE))
    SCALE_UP_UTC_HOUR=$((SCALE_UP_UTC_HOUR - 1))
fi

# Handle hour adjustment
if [[ $SCALE_UP_UTC_HOUR -lt 0 ]]; then
    SCALE_UP_UTC_HOUR=$((24 + SCALE_UP_UTC_HOUR))
fi

# Scale down time (local to UTC)
SCALE_DOWN_UTC_HOUR=$((SCALE_DOWN_HOUR - TIMEZONE_OFFSET_HOURS))
SCALE_DOWN_UTC_MINUTE=$((0 - TIMEZONE_OFFSET_MINUTES))

# Handle minute adjustment
if [[ $SCALE_DOWN_UTC_MINUTE -lt 0 ]]; then
    SCALE_DOWN_UTC_MINUTE=$((60 + SCALE_DOWN_UTC_MINUTE))
    SCALE_DOWN_UTC_HOUR=$((SCALE_DOWN_UTC_HOUR - 1))
fi

# Handle hour adjustment
if [[ $SCALE_DOWN_UTC_HOUR -lt 0 ]]; then
    SCALE_DOWN_UTC_HOUR=$((24 + SCALE_DOWN_UTC_HOUR))
fi

# Create CloudWatch Events Rules
print_status "📅 Creating CloudWatch Event rules"

# Scale UP rule
aws events put-rule \
    --name "${FUNCTION_NAME}-scale-up-weekdays" \
    --schedule-expression "cron($SCALE_UP_UTC_MINUTE $SCALE_UP_UTC_HOUR ? * MON-FRI *)" \
    --description "Scale up $CLUSTER_NAME cluster at $SCALE_UP_HOUR:00 $TIMEZONE_NAME on weekdays" \
    --state ENABLED \
    --region "$REGION"

# Scale DOWN rule
aws events put-rule \
    --name "${FUNCTION_NAME}-scale-down-weekdays" \
    --schedule-expression "cron($SCALE_DOWN_UTC_MINUTE $SCALE_DOWN_UTC_HOUR ? * MON-FRI *)" \
    --description "Scale down $CLUSTER_NAME cluster at $SCALE_DOWN_HOUR:00 $TIMEZONE_NAME on weekdays" \
    --state ENABLED \
    --region "$REGION"

# Weekend scale down rule (if enabled)
if [[ "$WEEKEND_SCALE_DOWN" == "true" ]]; then
    aws events put-rule \
        --name "${FUNCTION_NAME}-scale-down-weekend" \
        --schedule-expression "cron(0 3 ? * SAT *)" \
        --description "Ensure $CLUSTER_NAME cluster is scaled down on weekends" \
        --state ENABLED \
        --region "$REGION"
fi

# Add Lambda permissions for CloudWatch Events
print_status "🔒 Adding permissions for CloudWatch Events"

aws lambda add-permission \
    --function-name "$FUNCTION_NAME" \
    --statement-id "AllowExecutionFromCloudWatchScaleUp" \
    --action "lambda:InvokeFunction" \
    --principal "events.amazonaws.com" \
    --source-arn "arn:aws:events:${REGION}:${ACCOUNT_ID}:rule/${FUNCTION_NAME}-scale-up-weekdays" \
    --region "$REGION" 2>/dev/null || print_warning "Permission might already exist"

aws lambda add-permission \
    --function-name "$FUNCTION_NAME" \
    --statement-id "AllowExecutionFromCloudWatchScaleDown" \
    --action "lambda:InvokeFunction" \
    --principal "events.amazonaws.com" \
    --source-arn "arn:aws:events:${REGION}:${ACCOUNT_ID}:rule/${FUNCTION_NAME}-scale-down-weekdays" \
    --region "$REGION" 2>/dev/null || print_warning "Permission might already exist"

if [[ "$WEEKEND_SCALE_DOWN" == "true" ]]; then
    aws lambda add-permission \
        --function-name "$FUNCTION_NAME" \
        --statement-id "AllowExecutionFromCloudWatchWeekend" \
        --action "lambda:InvokeFunction" \
        --principal "events.amazonaws.com" \
        --source-arn "arn:aws:events:${REGION}:${ACCOUNT_ID}:rule/${FUNCTION_NAME}-scale-down-weekend" \
        --region "$REGION" 2>/dev/null || print_warning "Permission might already exist"
fi

# Create targets for CloudWatch Events
print_status "🎯 Creating CloudWatch Event targets"

aws events put-targets \
    --rule "${FUNCTION_NAME}-scale-up-weekdays" \
    --targets '[{"Id":"1","Arn":"arn:aws:lambda:'${REGION}':'${ACCOUNT_ID}':function:'${FUNCTION_NAME}'","Input":"{\"action\":\"scale_up\"}"}]' \
    --region "$REGION"

aws events put-targets \
    --rule "${FUNCTION_NAME}-scale-down-weekdays" \
    --targets '[{"Id":"1","Arn":"arn:aws:lambda:'${REGION}':'${ACCOUNT_ID}':function:'${FUNCTION_NAME}'","Input":"{\"action\":\"scale_down\"}"}]' \
    --region "$REGION"

if [[ "$WEEKEND_SCALE_DOWN" == "true" ]]; then
    aws events put-targets \
        --rule "${FUNCTION_NAME}-scale-down-weekend" \
        --targets '[{"Id":"1","Arn":"arn:aws:lambda:'${REGION}':'${ACCOUNT_ID}':function:'${FUNCTION_NAME}'","Input":"{\"action\":\"scale_down\"}"}]' \
        --region "$REGION"
fi

# Cleanup
rm -f lambda-function.zip lambda-execution-policy.json lambda-trust-policy.json

print_success "Deployment completed successfully!"
echo ""
print_status "📋 Summary:"
echo "   Function Name: $FUNCTION_NAME"
echo "   Region: $REGION"
echo "   Cluster: $CLUSTER_NAME"
echo "   Timezone: $TIMEZONE_NAME"
echo ""
print_status "⏰ Schedule:"
echo "   • Scale UP:   $SCALE_UP_HOUR:00 $TIMEZONE_NAME (${SCALE_UP_UTC_HOUR}:$(printf "%02d" $SCALE_UP_UTC_MINUTE) UTC) Mon-Fri"
echo "   • Scale DOWN: $SCALE_DOWN_HOUR:00 $TIMEZONE_NAME (${SCALE_DOWN_UTC_HOUR}:$(printf "%02d" $SCALE_DOWN_UTC_MINUTE) UTC) Mon-Fri"
if [[ "$WEEKEND_SCALE_DOWN" == "true" ]]; then
    echo "   • Weekend:    Stays scaled DOWN (Sat-Sun)"
fi
echo ""
print_status "🧪 Test commands:"
echo "   aws lambda invoke --function-name $FUNCTION_NAME --region $REGION response.json"
echo "   aws lambda invoke --function-name $FUNCTION_NAME --payload '{\"action\":\"scale_up\"}' --region $REGION response.json"
echo ""
print_status "📊 Monitor logs:"
echo "   aws logs tail /aws/lambda/$FUNCTION_NAME --follow --region $REGION"

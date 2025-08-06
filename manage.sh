#!/bin/bash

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
    echo "Generic Cluster Scheduler Management Tool"
    echo ""
    echo "Usage: $0 <command> [options]"
    echo ""
    echo "Commands:"
    echo "  deploy                Deploy scheduler for a cluster"
    echo "  list                  List all deployed schedulers"
    echo "  logs <function-name>  Show logs for a scheduler"
    echo "  test <function-name>  Test a scheduler function"
    echo "  status <function-name> Check status of cluster and scheduler"
    echo "  enable <function-name> Enable scheduler rules"
    echo "  disable <function-name> Disable scheduler rules"
    echo "  delete <function-name> Delete scheduler and all resources"
    echo "  create-config         Create new configuration file"
    echo ""
    echo "Deploy Options:"
    echo "  --config FILE         Configuration file to use"
    echo "  --name NAME          Custom function name"
    echo ""
    echo "Test Options:"
    echo "  --action ACTION      Action to test (scale_up, scale_down, auto)"
    echo ""
    echo "Examples:"
    echo "  $0 deploy --config configs/djibouti.env"
    echo "  $0 list"
    echo "  $0 logs djibouti-cluster-scheduler"
    echo "  $0 test djibouti-cluster-scheduler --action scale_up"
    echo "  $0 status djibouti-cluster-scheduler"
    echo "  $0 create-config production"
}

# List all deployed schedulers
list_schedulers() {
    print_status "📋 Listing all deployed cluster schedulers"
    
    # Get all Lambda functions with 'cluster-scheduler' in the name
    functions=$(aws lambda list-functions --query 'Functions[?contains(FunctionName, `cluster-scheduler`)].{Name:FunctionName,Runtime:Runtime,LastModified:LastModified}' --output table)
    
    if [[ -n "$functions" ]]; then
        echo "$functions"
    else
        print_warning "No cluster scheduler functions found"
    fi
    
    echo ""
    print_status "📅 CloudWatch Event Rules:"
    rules=$(aws events list-rules --query 'Rules[?contains(Name, `cluster-scheduler`)].{Name:Name,State:State,Description:Description}' --output table)
    
    if [[ -n "$rules" ]]; then
        echo "$rules"
    else
        print_warning "No cluster scheduler rules found"
    fi
}

# Show logs for a function
show_logs() {
    local function_name="$1"
    
    if [[ -z "$function_name" ]]; then
        print_error "Function name is required"
        return 1
    fi
    
    print_status "📊 Showing logs for $function_name"
    
    # Check if function exists
    if ! aws lambda get-function --function-name "$function_name" >/dev/null 2>&1; then
        print_error "Function '$function_name' not found"
        return 1
    fi
    
    # Show recent logs
    aws logs tail "/aws/lambda/$function_name" --follow
}

# Test a scheduler function
test_function() {
    local function_name="$1"
    local action="${2:-auto}"
    
    if [[ -z "$function_name" ]]; then
        print_error "Function name is required"
        return 1
    fi
    
    print_status "🧪 Testing function $function_name with action: $action"
    
    # Check if function exists
    if ! aws lambda get-function --function-name "$function_name" >/dev/null 2>&1; then
        print_error "Function '$function_name' not found"
        return 1
    fi
    
    # Create payload
    if [[ "$action" == "auto" ]]; then
        payload='{}'
    else
        payload="{\"action\":\"$action\"}"
    fi
    
    print_warning "⚠️ This will actually scale your cluster! Make sure this is safe to do."
    read -p "Do you want to continue? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        print_status "Test cancelled"
        return 0
    fi
    
    # Invoke function
    aws lambda invoke \
        --function-name "$function_name" \
        --payload "$payload" \
        response.json
    
    echo ""
    print_status "📄 Response:"
    cat response.json | jq '.' 2>/dev/null || cat response.json
    rm -f response.json
}

# Check status of cluster and scheduler
check_status() {
    local function_name="$1"
    
    if [[ -z "$function_name" ]]; then
        print_error "Function name is required"
        return 1
    fi
    
    print_status "🔍 Checking status for $function_name"
    
    # Get function configuration
    if ! config=$(aws lambda get-function --function-name "$function_name" 2>/dev/null); then
        print_error "Function '$function_name' not found"
        return 1
    fi
    
    # Extract cluster name and region from environment variables
    cluster_name=$(echo "$config" | jq -r '.Configuration.Environment.Variables.CLUSTER_NAME // empty')
    region=$(echo "$config" | jq -r '.Configuration.Environment.Variables.REGION // empty')
    
    if [[ -z "$cluster_name" || -z "$region" ]]; then
        print_error "Could not determine cluster name and region from function configuration"
        return 1
    fi
    
    print_success "Function: $function_name"
    print_success "Cluster: $cluster_name"
    print_success "Region: $region"
    
    # Check cluster exists
    if aws eks describe-cluster --name "$cluster_name" --region "$region" >/dev/null 2>&1; then
        print_success "Cluster '$cluster_name' is accessible"
        
        # Get node groups and their scaling configuration
        node_groups=$(aws eks list-nodegroups --cluster-name "$cluster_name" --region "$region" --query 'nodegroups' --output text)
        
        if [[ -n "$node_groups" ]]; then
            echo ""
            print_status "📊 Node Group Status:"
            for ng in $node_groups; do
                scaling_config=$(aws eks describe-nodegroup --cluster-name "$cluster_name" --nodegroup-name "$ng" --region "$region" --query 'nodegroup.scalingConfig' --output json)
                echo "   $ng: $scaling_config"
            done
        fi
    else
        print_error "Cluster '$cluster_name' not found in region '$region'"
    fi
    
    # Check CloudWatch rules
    echo ""
    print_status "📅 CloudWatch Rules Status:"
    rules=$(aws events list-rules --name-prefix "$function_name" --query 'Rules[].{Name:Name,State:State}' --output text)
    
    if [[ -n "$rules" ]]; then
        while IFS=$'\t' read -r name state; do
            if [[ "$state" == "ENABLED" ]]; then
                print_success "Rule '$name' is ENABLED"
            else
                print_warning "Rule '$name' is DISABLED"
            fi
        done <<< "$rules"
    else
        print_warning "No CloudWatch rules found for $function_name"
    fi
}

# Enable scheduler rules
enable_scheduler() {
    local function_name="$1"
    
    if [[ -z "$function_name" ]]; then
        print_error "Function name is required"
        return 1
    fi
    
    print_status "✅ Enabling scheduler rules for $function_name"
    
    # Get all rules for this function
    rules=$(aws events list-rules --name-prefix "$function_name" --query 'Rules[].Name' --output text)
    
    if [[ -n "$rules" ]]; then
        for rule in $rules; do
            aws events enable-rule --name "$rule"
            print_success "Enabled rule: $rule"
        done
    else
        print_warning "No rules found for $function_name"
    fi
}

# Disable scheduler rules
disable_scheduler() {
    local function_name="$1"
    
    if [[ -z "$function_name" ]]; then
        print_error "Function name is required"
        return 1
    fi
    
    print_status "⏸️ Disabling scheduler rules for $function_name"
    
    # Get all rules for this function
    rules=$(aws events list-rules --name-prefix "$function_name" --query 'Rules[].Name' --output text)
    
    if [[ -n "$rules" ]]; then
        for rule in $rules; do
            aws events disable-rule --name "$rule"
            print_success "Disabled rule: $rule"
        done
    else
        print_warning "No rules found for $function_name"
    fi
}

# Delete scheduler and all resources
delete_scheduler() {
    local function_name="$1"
    
    if [[ -z "$function_name" ]]; then
        print_error "Function name is required"
        return 1
    fi
    
    print_warning "⚠️ This will delete the scheduler function and all associated resources!"
    print_warning "Function: $function_name"
    
    read -p "Are you sure you want to delete this scheduler? (y/N): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        print_status "Deletion cancelled"
        return 0
    fi
    
    print_status "🗑️ Deleting scheduler: $function_name"
    
    # Delete CloudWatch Event targets and rules
    rules=$(aws events list-rules --name-prefix "$function_name" --query 'Rules[].Name' --output text)
    
    for rule in $rules; do
        # Remove targets first
        aws events remove-targets --rule "$rule" --ids "1" 2>/dev/null || true
        print_status "Removed targets for rule: $rule"
        
        # Delete rule
        aws events delete-rule --name "$rule" 2>/dev/null || true
        print_success "Deleted rule: $rule"
    done
    
    # Delete Lambda function
    if aws lambda delete-function --function-name "$function_name" 2>/dev/null; then
        print_success "Deleted Lambda function: $function_name"
    else
        print_warning "Could not delete Lambda function (might not exist)"
    fi
    
    # Delete IAM role
    role_name="${function_name}-role"
    
    # Delete role policy first
    aws iam delete-role-policy --role-name "$role_name" --policy-name "${role_name}-policy" 2>/dev/null || true
    
    # Delete role
    if aws iam delete-role --role-name "$role_name" 2>/dev/null; then
        print_success "Deleted IAM role: $role_name"
    else
        print_warning "Could not delete IAM role (might not exist)"
    fi
    
    print_success "Scheduler deletion completed!"
}

# Create new configuration file
create_config() {
    local cluster_name="$1"
    
    if [[ -z "$cluster_name" ]]; then
        read -p "Enter cluster name: " cluster_name
    fi
    
    if [[ -z "$cluster_name" ]]; then
        print_error "Cluster name is required"
        return 1
    fi
    
    local config_file="configs/${cluster_name}.env"
    
    if [[ -f "$config_file" ]]; then
        print_warning "Configuration file already exists: $config_file"
        read -p "Overwrite? (y/N): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            return 0
        fi
    fi
    
    print_status "📝 Creating configuration file: $config_file"
    
    # Interactive configuration
    read -p "AWS Region [$cluster_name is in]: " region
    read -p "Timezone name (e.g., UTC, IST, PST): " timezone_name
    read -p "Timezone offset hours from UTC (e.g., 5 for IST): " tz_hours
    read -p "Timezone offset minutes from UTC (e.g., 30 for IST): " tz_minutes
    read -p "Scale up hour (24h format, e.g., 8 for 8 AM): " scale_up_hour
    read -p "Scale down hour (24h format, e.g., 22 for 10 PM): " scale_down_hour
    read -p "Scale down on weekends? (true/false): " weekend_scale_down
    
    # Create configuration file
    mkdir -p configs
    
    cat > "$config_file" << EOF
# Configuration for $cluster_name cluster
CLUSTER_NAME=$cluster_name
REGION=${region:-us-east-1}
TIMEZONE_NAME=${timezone_name:-UTC}
TIMEZONE_OFFSET_HOURS=${tz_hours:-0}
TIMEZONE_OFFSET_MINUTES=${tz_minutes:-0}

# Schedule Configuration
SCALE_UP_HOUR=${scale_up_hour:-8}
SCALE_DOWN_HOUR=${scale_down_hour:-18}
WEEKEND_SCALE_DOWN=${weekend_scale_down:-true}

# Node Group Auto-discovery
AUTO_DISCOVER_NODEGROUPS=true

# Default scaling values
DEFAULT_SCALE_UP_MIN=1
DEFAULT_SCALE_UP_DESIRED=2
DEFAULT_SCALE_UP_MAX=5
DEFAULT_SCALE_DOWN_MIN=0
DEFAULT_SCALE_DOWN_DESIRED=0
DEFAULT_SCALE_DOWN_MAX=5

# Add specific node group configurations if needed:
# NODEGROUP_<name>_UP_MIN=1
# NODEGROUP_<name>_UP_DESIRED=3
# NODEGROUP_<name>_UP_MAX=5
# NODEGROUP_<name>_DOWN_MIN=0
# NODEGROUP_<name>_DOWN_DESIRED=0
# NODEGROUP_<name>_DOWN_MAX=5
EOF
    
    print_success "Configuration file created: $config_file"
    print_status "You can now deploy with: $0 deploy --config $config_file"
}

# Main command parser
case "$1" in
    deploy)
        shift
        exec ./deploy.sh "$@"
        ;;
    list)
        list_schedulers
        ;;
    logs)
        show_logs "$2"
        ;;
    test)
        action=""
        if [[ "$3" == "--action" ]]; then
            action="$4"
        fi
        test_function "$2" "$action"
        ;;
    status)
        check_status "$2"
        ;;
    enable)
        enable_scheduler "$2"
        ;;
    disable)
        disable_scheduler "$2"
        ;;
    delete)
        delete_scheduler "$2"
        ;;
    create-config)
        create_config "$2"
        ;;
    *)
        usage
        exit 1
        ;;
esac

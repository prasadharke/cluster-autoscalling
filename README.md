# Generic EKS Cluster Scheduler

A flexible, configurable Lambda-based solution for automatically scaling EKS clusters based on time schedules.

## Features

- ✅ **Multi-cluster Support**: Deploy schedulers for multiple clusters
- ✅ **Configurable Schedules**: Customize scale up/down times per cluster
- ✅ **Timezone Support**: Works with any timezone (IST, PST, UTC, etc.)
- ✅ **Node Group Management**: Auto-discover or manually configure node groups
- ✅ **Weekend Support**: Optional weekend scaling down
- ✅ **Environment-based Config**: Use `.env` files for each cluster
- ✅ **Management Tools**: Built-in management scripts for operations

## Quick Start

### 1. Create a Configuration
```bash
# Create config for your cluster
./manage.sh create-config production

# Or copy from template
cp configs/template.env configs/my-cluster.env
# Edit configs/my-cluster.env with your settings
```

### 2. Deploy the Scheduler
```bash
# Deploy with configuration
./manage.sh deploy --config configs/my-cluster.env

# Or use the deploy script directly
./deploy.sh --config configs/my-cluster.env
```

### 3. Manage Schedulers
```bash
# List all deployed schedulers
./manage.sh list

# Check status
./manage.sh status my-cluster-scheduler

# View logs
./manage.sh logs my-cluster-scheduler
```

## Configuration

### Basic Configuration (`configs/cluster.env`)

```bash
# Cluster Information
CLUSTER_NAME=my-production-cluster
REGION=us-east-1
TIMEZONE_NAME=PST
TIMEZONE_OFFSET_HOURS=-8
TIMEZONE_OFFSET_MINUTES=0

# Schedule (in local timezone)
SCALE_UP_HOUR=9          # 9 AM
SCALE_DOWN_HOUR=18       # 6 PM
WEEKEND_SCALE_DOWN=true  # Scale down on weekends

# Node Group Discovery
AUTO_DISCOVER_NODEGROUPS=true

# Default scaling for all node groups
DEFAULT_SCALE_UP_MIN=1
DEFAULT_SCALE_UP_DESIRED=3
DEFAULT_SCALE_UP_MAX=10
DEFAULT_SCALE_DOWN_MIN=0
DEFAULT_SCALE_DOWN_DESIRED=0
DEFAULT_SCALE_DOWN_MAX=10
```

### Advanced Node Group Configuration

For specific control over individual node groups:

```bash
# Disable auto-discovery to use only configured node groups
AUTO_DISCOVER_NODEGROUPS=false

# Configure specific node groups
# Format: NODEGROUP_<name>_<UP|DOWN>_<MIN|DESIRED|MAX>

# Production worker nodes
NODEGROUP_prod-workers_UP_MIN=3
NODEGROUP_prod-workers_UP_DESIRED=5
NODEGROUP_prod-workers_UP_MAX=10
NODEGROUP_prod-workers_DOWN_MIN=0
NODEGROUP_prod-workers_DOWN_DESIRED=0
NODEGROUP_prod-workers_DOWN_MAX=10

# Spot instances
NODEGROUP_spot-workers_UP_MIN=2
NODEGROUP_spot-workers_UP_DESIRED=4
NODEGROUP_spot-workers_UP_MAX=20
NODEGROUP_spot-workers_DOWN_MIN=0
NODEGROUP_spot-workers_DOWN_DESIRED=0
NODEGROUP_spot-workers_DOWN_MAX=20
```

### Timezone Examples

```bash
# India Standard Time (IST)
TIMEZONE_NAME=IST
TIMEZONE_OFFSET_HOURS=5
TIMEZONE_OFFSET_MINUTES=30

# Pacific Standard Time (PST)
TIMEZONE_NAME=PST
TIMEZONE_OFFSET_HOURS=-8
TIMEZONE_OFFSET_MINUTES=0

# Central European Time (CET)
TIMEZONE_NAME=CET
TIMEZONE_OFFSET_HOURS=1
TIMEZONE_OFFSET_MINUTES=0

# UTC
TIMEZONE_NAME=UTC
TIMEZONE_OFFSET_HOURS=0
TIMEZONE_OFFSET_MINUTES=0
```

## Management Commands

### Deployment
```bash
# Deploy new scheduler
./manage.sh deploy --config configs/production.env

# Deploy with custom name
./manage.sh deploy --config configs/staging.env --name staging-scheduler
```

### Operations
```bash
# List all schedulers
./manage.sh list

# Check cluster and scheduler status
./manage.sh status production-cluster-scheduler

# View real-time logs
./manage.sh logs production-cluster-scheduler

# Test scheduler (with confirmation prompt)
./manage.sh test production-cluster-scheduler --action scale_up
./manage.sh test production-cluster-scheduler --action scale_down
./manage.sh test production-cluster-scheduler --action auto
```

### Control
```bash
# Temporarily disable scheduler
./manage.sh disable production-cluster-scheduler

# Re-enable scheduler
./manage.sh enable production-cluster-scheduler

# Completely remove scheduler
./manage.sh delete production-cluster-scheduler
```

## File Structure

```
generic-cluster-scheduler/
├── lambda_function.py          # Generic Lambda function
├── deploy.sh                   # Deployment script
├── manage.sh                   # Management script
├── README.md                   # This file
└── configs/
    ├── template.env           # Configuration template
    ├── djibouti.env          # Example: Djibouti cluster config
    ├── staging.env           # Example: Staging config
    └── your-cluster.env      # Your cluster configs
```

## How It Works

1. **Lambda Function**: A single generic Python function that reads configuration from environment variables
2. **Environment Variables**: Each deployment sets specific environment variables from the config file
3. **CloudWatch Events**: Scheduled events trigger the Lambda function with specific actions
4. **EKS Integration**: Function uses AWS SDK to scale node groups based on configuration

### Schedule Logic

- **Weekdays**: Scale up at `SCALE_UP_HOUR`, scale down at `SCALE_DOWN_HOUR`
- **Weekends**: If `WEEKEND_SCALE_DOWN=true`, cluster stays scaled down
- **Timezone**: All times are calculated based on `TIMEZONE_OFFSET_HOURS/MINUTES`

### CloudWatch Events Created

For each deployment, these rules are created:
- `{function-name}-scale-up-weekdays`: Triggers scale up Monday-Friday
- `{function-name}-scale-down-weekdays`: Triggers scale down Monday-Friday  
- `{function-name}-scale-down-weekend`: Ensures weekend scale down (if enabled)

## Examples

### Example 1: Production Cluster (IST timezone)
```bash
# configs/production.env
CLUSTER_NAME=production-eks
REGION=ap-south-1
TIMEZONE_NAME=IST
TIMEZONE_OFFSET_HOURS=5
TIMEZONE_OFFSET_MINUTES=30
SCALE_UP_HOUR=9
SCALE_DOWN_HOUR=22
WEEKEND_SCALE_DOWN=true

# Deploy
./manage.sh deploy --config configs/production.env
```

### Example 2: Development Cluster (Auto-scale down aggressive)
```bash
# configs/dev.env
CLUSTER_NAME=dev-cluster
REGION=us-west-2
TIMEZONE_NAME=PST
TIMEZONE_OFFSET_HOURS=-8
TIMEZONE_OFFSET_MINUTES=0
SCALE_UP_HOUR=8
SCALE_DOWN_HOUR=17
WEEKEND_SCALE_DOWN=true
DEFAULT_SCALE_DOWN_DESIRED=0  # Complete scale down

# Deploy
./manage.sh deploy --config configs/dev.env
```

### Example 3: Multi-region Setup
```bash
# Deploy same cluster in different regions
cp configs/production.env configs/production-eu.env

# Edit production-eu.env
sed -i 's/REGION=us-east-1/REGION=eu-west-1/' configs/production-eu.env
sed -i 's/CLUSTER_NAME=production/CLUSTER_NAME=production-eu/' configs/production-eu.env

# Deploy both
./manage.sh deploy --config configs/production.env
./manage.sh deploy --config configs/production-eu.env
```

## Troubleshooting

### Common Issues

1. **Function not found**: Check if deployment was successful with `./manage.sh list`
2. **Permission denied**: Ensure AWS credentials have EKS and Lambda permissions  
3. **Cluster not found**: Verify cluster name and region in config file
4. **Time zone issues**: Double-check timezone offset calculations

### Debugging
```bash
# Check function configuration
aws lambda get-function --function-name cluster-scheduler --query 'Configuration.Environment'

# View recent logs
aws logs tail /aws/lambda/cluster-scheduler --start-time 1h

# Test manually
aws lambda invoke --function-name cluster-scheduler --payload '{"action":"scale_up"}' response.json
```

### Manual Override
```bash
# Emergency scale up
aws lambda invoke --function-name production-cluster-scheduler --payload '{"action":"scale_up"}' response.json

# Emergency scale down  
aws lambda invoke --function-name production-cluster-scheduler --payload '{"action":"scale_down"}' response.json
```

## Security

- **IAM Roles**: Each scheduler gets its own IAM role with minimal required permissions
- **Cluster Isolation**: Each function can only access its configured cluster
- **Resource ARNs**: IAM policies use specific resource ARNs, not wildcards

## Cost Optimization

- **Minimal Resources**: Lambda functions use 128MB memory, 5-minute timeout
- **Efficient Scheduling**: Uses CloudWatch Events, not continuous polling  
- **Pay-per-use**: Only charges when Lambda functions execute (typically twice daily)

## Monitoring

- **CloudWatch Logs**: All scaling actions are logged with details
- **CloudWatch Metrics**: Lambda execution metrics available
- **Event Rules**: Can be monitored in CloudWatch Events console

## Contributing

1. Test changes with development clusters first
2. Update configuration templates when adding new features
3. Ensure backward compatibility with existing deployments
4. Add examples for new configuration options

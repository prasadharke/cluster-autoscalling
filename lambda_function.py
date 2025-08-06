import json
import boto3
import logging
import os
from datetime import datetime, timezone, timedelta

logger = logging.getLogger()
logger.setLevel(logging.INFO)

def lambda_handler(event, context):
    """
    Generic Lambda function to scale EKS cluster node groups based on schedule
    Configurable via environment variables and event parameters
    """
    
    try:
        # Get configuration from environment variables or event
        config = get_configuration(event)
        
        # Initialize EKS client
        eks_client = boto3.client('eks', region_name=config['region'])
        
        # Get current time in specified timezone
        tz_offset_hours = config['timezone_offset_hours']
        tz_offset_minutes = config['timezone_offset_minutes']
        local_tz = timezone(timedelta(hours=tz_offset_hours, minutes=tz_offset_minutes))
        current_time_local = datetime.now(local_tz)
        current_hour = current_time_local.hour
        current_day = current_time_local.weekday()  # Monday=0, Sunday=6
        
        logger.info(f"Current {config['timezone_name']} time: {current_time_local}")
        logger.info(f"Current hour: {current_hour}, Current day: {current_day} (0=Monday, 6=Sunday)")
        logger.info(f"Cluster: {config['cluster_name']}, Region: {config['region']}")
        
        # Determine action based on event source or auto-detection
        action = event.get('action', 'auto')
        
        if action == 'scale_down' or (action == 'auto' and should_scale_down(current_hour, current_day, config)):
            scale_action = 'down'
            logger.info("Scaling DOWN cluster")
        elif action == 'scale_up' or (action == 'auto' and should_scale_up(current_hour, current_day, config)):
            scale_action = 'up'
            logger.info("Scaling UP cluster")
        else:
            logger.info("No scaling action required at this time")
            return {
                'statusCode': 200,
                'body': json.dumps({
                    'message': 'No scaling action required',
                    'current_time_local': current_time_local.isoformat(),
                    'current_day': get_day_name(current_day),
                    'current_hour': current_hour,
                    'cluster': config['cluster_name'],
                    'timezone': config['timezone_name']
                })
            }
        
        # Get node groups from cluster or use configured ones
        if config.get('auto_discover_nodegroups', True):
            response = eks_client.list_nodegroups(clusterName=config['cluster_name'])
            node_groups = response['nodegroups']
            logger.info(f"Auto-discovered node groups: {node_groups}")
        else:
            node_groups = list(config['nodegroup_configs'].keys())
            logger.info(f"Using configured node groups: {node_groups}")
        
        if not node_groups:
            logger.warning(f"No node groups found for cluster {config['cluster_name']}")
            return {
                'statusCode': 404,
                'body': json.dumps(f'No node groups found for cluster {config["cluster_name"]}')
            }
        
        # Scale each node group
        results = []
        for node_group_name in node_groups:
            try:
                # Get scaling configuration for this node group
                scaling_config = get_nodegroup_scaling_config(
                    eks_client, 
                    config, 
                    node_group_name, 
                    scale_action
                )
                
                action_desc = f"Scaling {scale_action.upper()} {node_group_name}"
                logger.info(f"{action_desc}: min={scaling_config['min']}, max={scaling_config['max']}, desired={scaling_config['desired']}")
                
                result = scale_node_group(
                    eks_client, 
                    config['cluster_name'], 
                    node_group_name,
                    scaling_config['desired'],
                    scaling_config['min'],
                    scaling_config['max']
                )
                
                results.append({
                    'node_group': node_group_name,
                    'action': scale_action,
                    'status': 'success',
                    'scaling_config': scaling_config,
                    'update_id': result.get('update', {}).get('id')
                })
                
            except Exception as e:
                logger.error(f"Error scaling node group {node_group_name}: {str(e)}")
                results.append({
                    'node_group': node_group_name,
                    'action': scale_action,
                    'status': 'error',
                    'error': str(e)
                })
        
        return {
            'statusCode': 200,
            'body': json.dumps({
                'message': f'Cluster {scale_action} scaling initiated successfully',
                'cluster': config['cluster_name'],
                'region': config['region'],
                'results': results,
                'timestamp_local': current_time_local.isoformat(),
                'timezone': config['timezone_name'],
                'day': get_day_name(current_day),
                'hour': current_hour
            }, default=str)
        }
        
    except Exception as e:
        logger.error(f"Error in lambda execution: {str(e)}")
        return {
            'statusCode': 500,
            'body': json.dumps({
                'error': str(e),
                'timestamp': datetime.now().isoformat()
            })
        }

def get_configuration(event):
    """Get configuration from environment variables and event parameters"""
    
    # Default configuration
    config = {
        'cluster_name': os.environ.get('CLUSTER_NAME', 'default-cluster'),
        'region': os.environ.get('AWS_REGION', os.environ.get('REGION', 'us-east-1')),
        'timezone_name': os.environ.get('TIMEZONE_NAME', 'UTC'),
        'timezone_offset_hours': int(os.environ.get('TIMEZONE_OFFSET_HOURS', '0')),
        'timezone_offset_minutes': int(os.environ.get('TIMEZONE_OFFSET_MINUTES', '0')),
        'scale_up_hour': int(os.environ.get('SCALE_UP_HOUR', '8')),
        'scale_down_hour': int(os.environ.get('SCALE_DOWN_HOUR', '22')),
        'weekend_scale_down': os.environ.get('WEEKEND_SCALE_DOWN', 'true').lower() == 'true',
        'auto_discover_nodegroups': os.environ.get('AUTO_DISCOVER_NODEGROUPS', 'true').lower() == 'true',
        'default_scale_up_min': int(os.environ.get('DEFAULT_SCALE_UP_MIN', '1')),
        'default_scale_up_desired': int(os.environ.get('DEFAULT_SCALE_UP_DESIRED', '2')),
        'default_scale_up_max': int(os.environ.get('DEFAULT_SCALE_UP_MAX', '5')),
        'default_scale_down_min': int(os.environ.get('DEFAULT_SCALE_DOWN_MIN', '0')),
        'default_scale_down_desired': int(os.environ.get('DEFAULT_SCALE_DOWN_DESIRED', '0')),
        'default_scale_down_max': int(os.environ.get('DEFAULT_SCALE_DOWN_MAX', '5')),
    }
    
    # Override with event parameters if provided
    if 'config' in event:
        config.update(event['config'])
    
    # Parse nodegroup configurations from environment
    nodegroup_configs = {}
    for key, value in os.environ.items():
        if key.startswith('NODEGROUP_'):
            parts = key.split('_')
            if len(parts) >= 4:  # NODEGROUP_<name>_<action>_<param>
                ng_name = parts[1]
                action = parts[2].lower()  # 'up' or 'down'
                param = parts[3].lower()   # 'min', 'max', 'desired'
                
                if ng_name not in nodegroup_configs:
                    nodegroup_configs[ng_name] = {'scale_up': {}, 'scale_down': {}}
                
                nodegroup_configs[ng_name][f'scale_{action}'][param] = int(value)
    
    config['nodegroup_configs'] = nodegroup_configs
    
    return config

def get_nodegroup_scaling_config(eks_client, config, node_group_name, scale_action):
    """Get scaling configuration for a specific node group and action"""
    
    # Check if we have specific configuration for this node group
    if node_group_name in config['nodegroup_configs']:
        ng_config = config['nodegroup_configs'][node_group_name]
        if f'scale_{scale_action}' in ng_config:
            action_config = ng_config[f'scale_{scale_action}']
            if 'min' in action_config and 'desired' in action_config and 'max' in action_config:
                return {
                    'min': action_config['min'],
                    'desired': action_config['desired'],
                    'max': action_config['max']
                }
    
    # Use default configuration or current node group settings
    if scale_action == 'up':
        return {
            'min': config['default_scale_up_min'],
            'desired': config['default_scale_up_desired'],
            'max': config['default_scale_up_max']
        }
    else:  # scale_down
        return {
            'min': config['default_scale_down_min'],
            'desired': config['default_scale_down_desired'],
            'max': config['default_scale_down_max']
        }

def should_scale_down(hour, day, config):
    """Determine if cluster should be scaled down based on configuration"""
    
    # Weekend scaling
    if config['weekend_scale_down'] and day >= 5:  # Saturday=5, Sunday=6
        return True
    
    # Weekday evening scaling
    if hour >= config['scale_down_hour']:
        return True
        
    return False

def should_scale_up(hour, day, config):
    """Determine if cluster should be scaled up based on configuration"""
    
    # No scaling up on weekends if weekend_scale_down is enabled
    if config['weekend_scale_down'] and day >= 5:
        return False
    
    # Business hours scaling
    if config['scale_up_hour'] <= hour < config['scale_down_hour']:
        return True
        
    return False

def scale_node_group(eks_client, cluster_name, node_group_name, desired, min_size, max_size):
    """Scale a specific node group"""
    
    response = eks_client.update_nodegroup_config(
        clusterName=cluster_name,
        nodegroupName=node_group_name,
        scalingConfig={
            'minSize': min_size,
            'maxSize': max_size,
            'desiredSize': desired
        }
    )
    
    logger.info(f"Node group {node_group_name} scaling update initiated: desired={desired}, min={min_size}, max={max_size}")
    return response

def get_day_name(day_num):
    """Convert day number to day name"""
    days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday']
    return days[day_num]

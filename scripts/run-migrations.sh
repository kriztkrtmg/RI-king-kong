#!/usr/bin/env bash
# =============================================================================
# Run Kong Migrations as an ECS Fargate Task
# =============================================================================
# Runs the one-shot migration task and waits for completion.
# Use before starting/updating the Kong gateway service.
#
# Usage:
#   ./run-migrations.sh <environment>        # bootstrap (first run)
#   ./run-migrations.sh <environment> up      # upgrade (subsequent runs)
#
# Examples:
#   ./run-migrations.sh staging
#   ./run-migrations.sh production up
# =============================================================================

set -euo pipefail

ENVIRONMENT="${1:?Usage: $0 <dev|staging|production> [up]}"
MIGRATION_TYPE="${2:-bootstrap}"
REGION="${AWS_REGION:-us-east-1}"

echo "==> Running Kong migrations (${MIGRATION_TYPE}) for ${ENVIRONMENT}..."

# Resolve Terraform outputs
TF_DIR="$(dirname "$0")/../terraform/environments/${ENVIRONMENT}"
if [ ! -d "${TF_DIR}" ]; then
  echo "ERROR: Terraform directory not found: ${TF_DIR}"
  exit 1
fi

CLUSTER_ARN=$(cd "${TF_DIR}" && terraform output -raw gateway_service_name 2>/dev/null | sed 's|-gateway-service||')

# Determine which task definition to use
if [ "${MIGRATION_TYPE}" = "up" ]; then
  TASK_DEF_FAMILY="kong-${ENVIRONMENT}-migrations-up"
else
  TASK_DEF_FAMILY="kong-${ENVIRONMENT}-migrations"
fi

echo "==> Cluster: ${CLUSTER_ARN}"
echo "==> Task Definition: ${TASK_DEF_FAMILY}"

# Get network configuration from the running gateway service
GATEWAY_SERVICE="kong-${ENVIRONMENT}-gateway-service"

NETWORK_CONFIG=$(aws ecs describe-services \
  --cluster "${CLUSTER_ARN}" \
  --services "${GATEWAY_SERVICE}" \
  --region "${REGION}" \
  --query 'services[0].networkConfiguration' \
  --output json 2>/dev/null || echo "")

if [ -z "${NETWORK_CONFIG}" ] || [ "${NETWORK_CONFIG}" = "null" ]; then
  echo "ERROR: Could not retrieve network config from ${GATEWAY_SERVICE}."
  echo "If this is the first deployment, provide SUBNETS and SECURITY_GROUP env vars."

  SUBNETS="${SUBNETS:?Set SUBNETS env var (comma-separated subnet IDs)}"
  SECURITY_GROUP="${SECURITY_GROUP:?Set SECURITY_GROUP env var}"

  NETWORK_CONFIG=$(cat <<EOF
{
  "awsvpcConfiguration": {
    "subnets": $(echo "${SUBNETS}" | jq -R 'split(",")'),
    "securityGroups": ["${SECURITY_GROUP}"],
    "assignPublicIp": "DISABLED"
  }
}
EOF
)
fi

echo "==> Starting migration task..."
TASK_ARN=$(aws ecs run-task \
  --cluster "${CLUSTER_ARN}" \
  --task-definition "${TASK_DEF_FAMILY}" \
  --launch-type FARGATE \
  --network-configuration "${NETWORK_CONFIG}" \
  --region "${REGION}" \
  --query 'tasks[0].taskArn' \
  --output text)

if [ -z "${TASK_ARN}" ] || [ "${TASK_ARN}" = "None" ]; then
  echo "ERROR: Failed to start migration task."
  exit 1
fi

echo "==> Migration task started: ${TASK_ARN}"
echo "==> Waiting for task to complete..."

aws ecs wait tasks-stopped \
  --cluster "${CLUSTER_ARN}" \
  --tasks "${TASK_ARN}" \
  --region "${REGION}"

EXIT_CODE=$(aws ecs describe-tasks \
  --cluster "${CLUSTER_ARN}" \
  --tasks "${TASK_ARN}" \
  --region "${REGION}" \
  --query 'tasks[0].containers[0].exitCode' \
  --output text)

if [ "${EXIT_CODE}" = "0" ]; then
  echo "==> Migrations completed successfully."
else
  echo "ERROR: Migration task exited with code ${EXIT_CODE}."
  echo "Check CloudWatch logs: /ecs/kong-${ENVIRONMENT}-migrations"
  exit 1
fi

#!/usr/bin/env bash
# =============================================================================
# Phase 2 — Migrate Existing Services Behind Kong
# =============================================================================
# This script registers an existing ECS service behind Kong and provides
# the DNS cutover commands for Route53 weighted routing.
#
# Strategy: Weighted DNS cutover (not instant switch)
#   Step 1: Register service in Kong
#   Step 2: Create Route53 weighted record (weight=0 for Kong)
#   Step 3: Shift weight gradually (0 -> 10 -> 50 -> 100)
#   Step 4: Remove old direct Route53 record
#
# Usage:
#   ./migrate-existing-services.sh <KONG_ADMIN_URL> <service-config-file>
#
# Service config file format (JSON):
#   {
#     "name": "my-service",
#     "host": "internal-my-alb-123.us-east-1.elb.amazonaws.com",
#     "port": 8080,
#     "path": "/my-service",
#     "routes": ["/my-service"],
#     "rate_limit_minute": 120,
#     "health_path": "/my-service/health"
#   }
# =============================================================================

set -euo pipefail

KONG_ADMIN="${1:?Usage: $0 <KONG_ADMIN_URL> <service-config.json>}"
CONFIG_FILE="${2:?Provide a service config JSON file}"

if [ ! -f "${CONFIG_FILE}" ]; then
  echo "ERROR: Config file not found: ${CONFIG_FILE}"
  exit 1
fi

SERVICE_NAME=$(jq -r '.name' "${CONFIG_FILE}")
SERVICE_HOST=$(jq -r '.host' "${CONFIG_FILE}")
SERVICE_PORT=$(jq -r '.port' "${CONFIG_FILE}")
SERVICE_PATH=$(jq -r '.path' "${CONFIG_FILE}")
RATE_LIMIT=$(jq -r '.rate_limit_minute // 120' "${CONFIG_FILE}")
HEALTH_PATH=$(jq -r '.health_path // ""' "${CONFIG_FILE}")

echo "==> Migrating service: ${SERVICE_NAME}"
echo "    Host: ${SERVICE_HOST}:${SERVICE_PORT}"
echo "    Path: ${SERVICE_PATH}"

# Step 1: Register service in Kong
echo ""
echo "==> Step 1: Registering service in Kong..."

curl -sf -X PUT "${KONG_ADMIN}/services/${SERVICE_NAME}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "'"${SERVICE_NAME}"'",
    "protocol": "http",
    "host": "'"${SERVICE_HOST}"'",
    "port": '"${SERVICE_PORT}"',
    "path": "'"${SERVICE_PATH}"'",
    "retries": 3,
    "connect_timeout": 5000,
    "write_timeout": 60000,
    "read_timeout": 60000
  }' | jq .

# Step 2: Register routes
echo ""
echo "==> Step 2: Registering routes..."

ROUTES=$(jq -c '.routes[]' "${CONFIG_FILE}")
ROUTE_INDEX=0
for ROUTE_PATH in ${ROUTES}; do
  ROUTE_PATH_CLEAN=$(echo "${ROUTE_PATH}" | tr -d '"')
  ROUTE_NAME="${SERVICE_NAME}-route-${ROUTE_INDEX}"

  curl -sf -X PUT "${KONG_ADMIN}/services/${SERVICE_NAME}/routes/${ROUTE_NAME}" \
    -H "Content-Type: application/json" \
    -d '{
      "name": "'"${ROUTE_NAME}"'",
      "paths": ["'"${ROUTE_PATH_CLEAN}"'"],
      "strip_path": false,
      "preserve_host": false,
      "protocols": ["http", "https"]
    }' | jq .

  ROUTE_INDEX=$((ROUTE_INDEX + 1))
done

# Step 3: Add plugins
echo ""
echo "==> Step 3: Configuring plugins..."

curl -sf -X POST "${KONG_ADMIN}/services/${SERVICE_NAME}/plugins" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "rate-limiting",
    "config": {
      "minute": '"${RATE_LIMIT}"',
      "policy": "local",
      "fault_tolerant": true
    }
  }' | jq .

curl -sf -X POST "${KONG_ADMIN}/services/${SERVICE_NAME}/plugins" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "key-auth",
    "config": {
      "key_names": ["X-API-Key"],
      "hide_credentials": true
    }
  }' | jq .

# Step 4: Health route (unauthenticated)
if [ -n "${HEALTH_PATH}" ] && [ "${HEALTH_PATH}" != "null" ]; then
  echo ""
  echo "==> Step 4: Registering health route..."

  curl -sf -X PUT "${KONG_ADMIN}/services/${SERVICE_NAME}/routes/${SERVICE_NAME}-health" \
    -H "Content-Type: application/json" \
    -d '{
      "name": "'"${SERVICE_NAME}"'-health",
      "paths": ["'"${HEALTH_PATH}"'"],
      "strip_path": false,
      "protocols": ["http", "https"]
    }' | jq .
fi

# Step 5: Verification
echo ""
echo "==> Step 5: Verify the service is proxying correctly..."
echo ""
echo "  Test via Kong proxy:"
echo "    curl -v https://<kong-proxy-domain>${SERVICE_PATH}/health"
echo ""
echo "  Compare response with direct access:"
echo "    curl -v http://${SERVICE_HOST}:${SERVICE_PORT}${HEALTH_PATH}"
echo ""

# Step 6: DNS cutover instructions
echo "============================================================"
echo "  DNS CUTOVER PLAN (Route53 Weighted Routing)"
echo "============================================================"
echo ""
echo "  Phase A — Add Kong as weighted target (weight=0, canary):"
echo ""
echo "    aws route53 change-resource-record-sets \\"
echo "      --hosted-zone-id <ZONE_ID> \\"
echo "      --change-batch '{"
echo "        \"Changes\": [{"
echo "          \"Action\": \"UPSERT\","
echo "          \"ResourceRecordSet\": {"
echo "            \"Name\": \"<current-service-domain>\","
echo "            \"Type\": \"A\","
echo "            \"SetIdentifier\": \"kong\","
echo "            \"Weight\": 0,"
echo "            \"AliasTarget\": {"
echo "              \"HostedZoneId\": \"<kong-alb-zone-id>\","
echo "              \"DNSName\": \"<kong-proxy-alb-dns>\","
echo "              \"EvaluateTargetHealth\": true"
echo "            }"
echo "          }"
echo "        }]"
echo "      }'"
echo ""
echo "  Phase B — Shift traffic gradually:"
echo "    Weight 10  → 10% through Kong (monitor errors/latency)"
echo "    Weight 50  → 50% through Kong (monitor for 1 hour)"
echo "    Weight 100 → 100% through Kong"
echo "    Remove old weighted record → Kong is sole target"
echo ""
echo "  Phase C — Cleanup:"
echo "    Remove old ALB listener rule for ${SERVICE_PATH}"
echo "    (Keep old target group for rollback for 48h)"
echo "============================================================"

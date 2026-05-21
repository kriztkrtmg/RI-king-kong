#!/usr/bin/env bash
# =============================================================================
# Kong Admin API — Register Services & Routes (Athena + Oracle + AgencyHeight)
# =============================================================================
# Configures Kong services, routes, plugins, and consumers via the Admin API.
# Run after Kong is healthy: ./setup-services.sh <KONG_ADMIN_URL>
#
# For local dev:   ./setup-services.sh http://localhost:8001
# For staging:     ./setup-services.sh https://staging.kong-admin.joinhobnob.com
# For production:  ./setup-services.sh https://kong-admin.joinhobnob.com
#
# Auth strategy (layered):
#   Kong layer  → API key (service-to-service) OR JWT signature validation
#   Service layer → Auth0 audience + scope + claims authorization
# =============================================================================

set -euo pipefail

KONG_ADMIN="${1:?Usage: $0 <KONG_ADMIN_URL>}"

# Auth0 domains — each service can have its own tenant.
# Set AUTH0_DOMAINS (comma-separated) for multiple tenants, or AUTH0_DOMAIN for a single one.
# Examples:
#   AUTH0_DOMAIN=renegade.us.auth0.com                              # single tenant (all services)
#   AUTH0_DOMAINS=renegade.us.auth0.com,agencyheight-dev.us.auth0.com  # multiple tenants
AUTH0_DOMAIN="${AUTH0_DOMAIN:-renegade.us.auth0.com}"
AUTH0_DOMAINS="${AUTH0_DOMAINS:-${AUTH0_DOMAIN}}"

# Build CORS origin entries from AUTH0_DOMAINS (for Auth0 Classic Login cross-origin calls)
_CORS_AUTH0=""
IFS=',' read -ra _AD <<< "${AUTH0_DOMAINS}"
for _d in "${_AD[@]}"; do
  _d="${_d// /}"
  _CORS_AUTH0="${_CORS_AUTH0}, \"https://${_d}\""
done

echo "==> Waiting for Kong Admin API at ${KONG_ADMIN}..."
for i in $(seq 1 30); do
  if curl -sf "${KONG_ADMIN}/status" > /dev/null 2>&1; then
    echo "==> Kong is ready."
    break
  fi
  if [ "$i" -eq 30 ]; then
    echo "ERROR: Kong Admin API not reachable after 30 attempts."
    exit 1
  fi
  sleep 2
done

# ---------------------------------------------------------------------------
# Helper: idempotent PUT (create or update)
# ---------------------------------------------------------------------------
kong_put() {
  local path="$1"
  local data="$2"
  local status
  status=$(curl -s -o /dev/null -w '%{http_code}' -X PUT \
    "${KONG_ADMIN}${path}" \
    -H "Content-Type: application/json" \
    -d "${data}")
  if [[ "${status}" =~ ^(200|201)$ ]]; then
    echo "  OK  ${path}"
  else
    echo "  FAIL ${path} (HTTP ${status})"
    curl -s -X PUT "${KONG_ADMIN}${path}" -H "Content-Type: application/json" -d "${data}"
    echo ""
    return 1
  fi
}

# Delete an existing plugin by name on a service (allows kong_post to recreate with updated config)
kong_delete_plugin() {
  local service="$1"
  local plugin_name="$2"
  local _id
  _id=$(curl -s "${KONG_ADMIN}/services/${service}/plugins" \
    | jq -r --arg name "$plugin_name" '.data[] | select(.name == $name) | .id' | head -1)
  if [ -n "$_id" ] && [ "$_id" != "null" ]; then
    curl -s -X DELETE "${KONG_ADMIN}/services/${service}/plugins/${_id}" > /dev/null
    echo "  DEL  /services/${service}/plugins/${plugin_name} (${_id})"
  fi
}

# Delete an existing plugin by name on a route
kong_delete_plugin_on_route() {
  local route="$1"
  local plugin_name="$2"
  local _id
  _id=$(curl -s "${KONG_ADMIN}/routes/${route}/plugins" \
    | jq -r --arg name "$plugin_name" '.data[] | select(.name == $name) | .id' | head -1)
  if [ -n "$_id" ] && [ "$_id" != "null" ]; then
    curl -s -X DELETE "${KONG_ADMIN}/routes/${route}/plugins/${_id}" > /dev/null
    echo "  DEL  /routes/${route}/plugins/${plugin_name} (${_id})"
  fi
}

kong_post() {
  local path="$1"
  local data="$2"
  local status
  status=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    "${KONG_ADMIN}${path}" \
    -H "Content-Type: application/json" \
    -d "${data}")
  if [[ "${status}" =~ ^(200|201|409)$ ]]; then
    echo "  OK  ${path} (${status})"
  else
    echo "  FAIL ${path} (HTTP ${status})"
    curl -s -X POST "${KONG_ADMIN}${path}" -H "Content-Type: application/json" -d "${data}"
    echo ""
    return 1
  fi
}

# =============================================================================
# 1. SERVICES
# =============================================================================
# Upstream targeting strategy:
#
#   Phase 1 (recommended): Kong → existing ALB (hn-alb-staging / hn-alb-production)
#     - Services already registered behind the shared ALB with path-based routing
#     - Kong targets the ALB DNS on HTTPS :443 — the ALB routes /athena/* and /oracle/*
#     - Zero changes to existing service infrastructure
#     - Extra hop: Kong ALB → hn-alb → ECS tasks
#
#   Phase 2 (optional optimization): Kong → ECS Service Discovery
#     - Set up AWS Cloud Map namespace (e.g. internal.hobnob)
#     - Kong targets service.internal.hobnob:8099 directly, bypassing hn-alb
#     - Lower latency, but requires Cloud Map + DNS namespace setup
#
# Environment variables:
#   UPSTREAM_ALB_HOST  — DNS name of existing ALB (default for all services)
#   ATHENA_HOST/PORT   — Override for Athena if using Service Discovery
#   ORACLE_HOST/PORT   — Override for Oracle if using Service Discovery
#
# Examples:
#   Phase 1 (via hn-alb):
#     UPSTREAM_ALB_HOST=hn-alb-staging-123456.us-east-1.elb.amazonaws.com
#
#   Phase 2 (Service Discovery):
#     ATHENA_HOST=athena-staging-service.internal.hobnob ATHENA_PORT=8099
#
#   Local Docker:
#     ATHENA_HOST=host.docker.internal ATHENA_PORT=8099
# =============================================================================

UPSTREAM_ALB_HOST="${UPSTREAM_ALB_HOST:-}"
ATHENA_HOST="${ATHENA_HOST:-${UPSTREAM_ALB_HOST}}"
ORACLE_HOST="${ORACLE_HOST:-${UPSTREAM_ALB_HOST}}"
AGENCYHEIGHT_HOST="${AGENCYHEIGHT_HOST:-${UPSTREAM_ALB_HOST}}"

# When targeting the existing ALB, use HTTPS (ALB terminates TLS)
# and let path routing in the ALB forward to the right target group.
# When targeting services directly (Service Discovery), use HTTP on the service port.
# Port defaults are set per-branch to avoid the first assignment winning via ${:-}.
if [ -n "${UPSTREAM_ALB_HOST}" ]; then
  UPSTREAM_PROTOCOL="${UPSTREAM_PROTOCOL:-https}"
  ATHENA_PORT="${ATHENA_PORT:-443}"
  ORACLE_PORT="${ORACLE_PORT:-443}"
  AGENCYHEIGHT_PORT="${AGENCYHEIGHT_PORT:-443}"
  echo ""
  echo "==> Upstream mode: via existing ALB (${UPSTREAM_ALB_HOST})"
  echo "    Protocol: ${UPSTREAM_PROTOCOL}"
  echo "    Athena: ${ATHENA_PORT}, Oracle: ${ORACLE_PORT}, AgencyHeight: ${AGENCYHEIGHT_PORT}"
else
  UPSTREAM_PROTOCOL="${UPSTREAM_PROTOCOL:-http}"
  ATHENA_PORT="${ATHENA_PORT:-8099}"
  ORACLE_PORT="${ORACLE_PORT:-8098}"
  AGENCYHEIGHT_PORT="${AGENCYHEIGHT_PORT:-8080}"
  echo ""
  echo "==> Upstream mode: direct (Service Discovery / local Docker)"
  echo "    Athena: ${ATHENA_HOST}:${ATHENA_PORT}, Oracle: ${ORACLE_HOST}:${ORACLE_PORT}, AgencyHeight: ${AGENCYHEIGHT_HOST}:${AGENCYHEIGHT_PORT}"
fi

if [ -z "${ATHENA_HOST}" ] || [ -z "${ORACLE_HOST}" ] || [ -z "${AGENCYHEIGHT_HOST}" ]; then
  echo "ERROR: Set UPSTREAM_ALB_HOST or individual ATHENA_HOST/ORACLE_HOST/AGENCYHEIGHT_HOST env vars."
  exit 1
fi

echo ""
echo "==> Registering services..."

# No service-level path — routes use strip_path: false so the full path
# (e.g. /athena/health/ready, /oracle/api/v1/npn/resolve) is forwarded as-is.
# A service path here would cause double-prefixing (e.g. /oracle/oracle/...).
kong_put "/services/athena-service" '{
  "name": "athena-service",
  "protocol": "'"${UPSTREAM_PROTOCOL}"'",
  "host": "'"${ATHENA_HOST}"'",
  "port": '"${ATHENA_PORT}"',
  "retries": 3,
  "connect_timeout": 5000,
  "write_timeout": 60000,
  "read_timeout": 60000
}'

kong_put "/services/oracle-service" '{
  "name": "oracle-service",
  "protocol": "'"${UPSTREAM_PROTOCOL}"'",
  "host": "'"${ORACLE_HOST}"'",
  "port": '"${ORACLE_PORT}"',
  "retries": 3,
  "connect_timeout": 5000,
  "write_timeout": 60000,
  "read_timeout": 60000
}'

# AgencyHeight Platform — Spring Boot API.
# No service-level path: Kong strips /agencyheight prefix (strip_path: true on route),
# so upstream receives /api/v1/... which matches hn-alb listener rule and Spring Boot routes.
#
# Two services are created for AgencyHeight:
#   agencyheight-service        — authenticated routes (key-auth + jwt applied)
#   agencyheight-public-service — public routes (no auth, no request-termination)
# Both point to the same upstream. This avoids the strip_path problem where
# sub-routes with longer paths strip too much of the URL.
kong_put "/services/agencyheight-service" '{
  "name": "agencyheight-service",
  "protocol": "'"${UPSTREAM_PROTOCOL}"'",
  "host": "'"${AGENCYHEIGHT_HOST}"'",
  "port": '"${AGENCYHEIGHT_PORT}"',
  "retries": 3,
  "connect_timeout": 5000,
  "write_timeout": 60000,
  "read_timeout": 60000
}'

kong_put "/services/agencyheight-public-service" '{
  "name": "agencyheight-public-service",
  "protocol": "'"${UPSTREAM_PROTOCOL}"'",
  "host": "'"${AGENCYHEIGHT_HOST}"'",
  "port": '"${AGENCYHEIGHT_PORT}"',
  "retries": 3,
  "connect_timeout": 5000,
  "write_timeout": 60000,
  "read_timeout": 60000
}'

# =============================================================================
# 2. ROUTES
# =============================================================================

echo ""
echo "==> Registering routes..."

kong_put "/services/athena-service/routes/athena-route" '{
  "name": "athena-route",
  "paths": ["/athena"],
  "strip_path": false,
  "preserve_host": false,
  "protocols": ["http", "https"]
}'

kong_put "/services/oracle-service/routes/oracle-route" '{
  "name": "oracle-route",
  "paths": ["/oracle"],
  "strip_path": false,
  "preserve_host": false,
  "protocols": ["http", "https"]
}'

# AgencyHeight: strip /agencyheight prefix — upstream receives /api/v1/..., /actuator/...
kong_put "/services/agencyheight-service/routes/agencyheight-route" '{
  "name": "agencyheight-route",
  "paths": ["/agencyheight"],
  "strip_path": true,
  "preserve_host": false,
  "protocols": ["http", "https"]
}'

# =============================================================================
# 3. PLUGINS — Global
# =============================================================================

echo ""
echo "==> Configuring global plugins..."

# Rate limiting (global default — override per-service or per-consumer)
kong_post "/plugins" '{
  "name": "rate-limiting",
  "config": {
    "minute": 120,
    "hour": 5000,
    "policy": "local",
    "fault_tolerant": true,
    "hide_client_headers": false
  }
}'

# Request size limit
kong_post "/plugins" '{
  "name": "request-size-limiting",
  "config": {
    "allowed_payload_size": 10,
    "size_unit": "megabytes"
  }
}'

# Correlation ID for distributed tracing
kong_post "/plugins" '{
  "name": "correlation-id",
  "config": {
    "header_name": "X-Request-ID",
    "generator": "uuid#counter",
    "echo_downstream": true
  }
}'

# Request/Response logging (stdout -> CloudWatch via awslogs driver)
kong_post "/plugins" '{
  "name": "file-log",
  "config": {
    "path": "/dev/stdout",
    "reopen": false
  }
}'

# Strip internal headers from responses
kong_post "/plugins" '{
  "name": "response-transformer",
  "config": {
    "remove": {
      "headers": ["X-Powered-By", "Server"]
    }
  }
}'

# IP restriction (optional — restrict to VPC CIDR for internal-only services)
# Uncomment and configure if needed:
# kong_post "/plugins" '{
#   "name": "ip-restriction",
#   "config": {
#     "allow": ["10.0.0.0/8", "172.16.0.0/12"]
#   }
# }'

# =============================================================================
# 4. PLUGINS — Per-Service
# =============================================================================

echo ""
echo "==> Configuring per-service plugins..."

# Athena: higher rate limits (enrichment can be bursty)
kong_post "/services/athena-service/plugins" '{
  "name": "rate-limiting",
  "config": {
    "minute": 300,
    "hour": 10000,
    "policy": "local",
    "fault_tolerant": true
  }
}'

# Oracle: stricter rate limits (NIPR costs money per call)
kong_post "/services/oracle-service/plugins" '{
  "name": "rate-limiting",
  "config": {
    "minute": 60,
    "hour": 2000,
    "policy": "local",
    "fault_tolerant": true
  }
}'

# AgencyHeight: moderate rate limits
kong_post "/services/agencyheight-service/plugins" '{
  "name": "rate-limiting",
  "config": {
    "minute": 1000,
    "hour": 30000,
    "policy": "local",
    "fault_tolerant": true
  }
}'

# AgencyHeight: CORS for SPA clients + Auth0 Classic Login
kong_delete_plugin "agencyheight-service" "cors"
kong_post "/services/agencyheight-service/plugins" '{
  "name": "cors",
  "config": {
    "origins": ["https://*.agencyheight.com", "https://dev.agents.agencyheight.com", "https://staging.agents.agencyheight.com", "https://agents.agencyheight.com", "https://agencyheight.com", "http://localhost:3000"'"${_CORS_AUTH0}"'],
    "methods": ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    "headers": ["Authorization", "Content-Type", "X-API-Key", "X-Request-ID", "X-Timezone", "Cache-Control", "Idempotency-Key"],
    "exposed_headers": ["X-Request-ID"],
    "credentials": true,
    "max_age": 3600
  }
}'

# =============================================================================
# 5. CONSUMERS
# =============================================================================

echo ""
echo "==> Creating consumers..."

# Internal services — other microservices calling Athena/Oracle
kong_put "/consumers/internal-services" '{
  "username": "internal-services",
  "custom_id": "internal-services"
}'

# SaaS integrations — external partners (EZLynx, etc.)
kong_put "/consumers/saas-integrations" '{
  "username": "saas-integrations",
  "custom_id": "saas-integrations"
}'

# Anonymous consumer — used to allow unauthenticated health checks
kong_put "/consumers/anonymous" '{
  "username": "anonymous",
  "custom_id": "anonymous"
}'

ANON_CONSUMER_ID=$(curl -s "${KONG_ADMIN}/consumers/anonymous" | jq -r '.id')
if [ -z "${ANON_CONSUMER_ID}" ] || [ "${ANON_CONSUMER_ID}" = "null" ]; then
  echo "ERROR: Failed to retrieve anonymous consumer ID. Aborting."
  exit 1
fi
echo "  Anonymous consumer ID: ${ANON_CONSUMER_ID}"

# =============================================================================
# 6. AUTHENTICATION — Layered (API Key + JWT)
# =============================================================================
# Strategy:
#   - key-auth:  service-to-service calls (internal microservices, SaaS partners)
#   - jwt:       end-user requests carrying Auth0 Bearer tokens
#
# Kong validates EITHER key-auth OR jwt (logical OR via anonymous fallthrough).
# Upstream services still validate audience/scopes/claims themselves.
#
# Flow for each request type:
#   Internal svc → X-API-Key header  → Kong key-auth ✓ → upstream
#   End user     → Authorization: Bearer <jwt> → Kong jwt ✓ → upstream (re-validates audience/scopes)
#   Health check → no credentials    → anonymous fallthrough → upstream /health
# =============================================================================

echo ""
echo "==> Configuring authentication (key-auth + JWT)..."

# --- Step 6a: key-auth plugin (allows API key OR falls through to JWT) ---

kong_post "/services/athena-service/plugins" '{
  "name": "key-auth",
  "config": {
    "key_names": ["X-API-Key"],
    "hide_credentials": true,
    "anonymous": "'"${ANON_CONSUMER_ID}"'"
  }
}'

kong_post "/services/oracle-service/plugins" '{
  "name": "key-auth",
  "config": {
    "key_names": ["X-API-Key"],
    "hide_credentials": true,
    "anonymous": "'"${ANON_CONSUMER_ID}"'"
  }
}'

kong_post "/services/agencyheight-service/plugins" '{
  "name": "key-auth",
  "config": {
    "key_names": ["X-API-Key"],
    "hide_credentials": true,
    "anonymous": "'"${ANON_CONSUMER_ID}"'"
  }
}'

# --- Step 6b: JWT plugin (validates Auth0 tokens at gateway level) ---
# When key-auth fails (no API key), request falls through to anonymous consumer.
# JWT plugin then checks for a Bearer token. If valid → pass to upstream.
# If both fail → 401.
#
# Kong's jwt plugin matches the JWT's `iss` claim against the credential's `key`
# field to find the correct public key. Each Auth0 tenant needs its own credential.
#
# Multiple tenants are supported via AUTH0_DOMAINS (comma-separated):
#   AUTH0_DOMAINS=renegade.us.auth0.com,agencyheight-dev.us.auth0.com

echo ""
echo "==> Configuring Auth0 JWT validation at gateway..."

kong_put "/consumers/auth0-users" '{
  "username": "auth0-users",
  "custom_id": "auth0-jwt-consumer"
}'

# Register JWT credentials for each Auth0 domain (tenant)
IFS=',' read -ra DOMAINS <<< "${AUTH0_DOMAINS}"
for DOMAIN in "${DOMAINS[@]}"; do
  DOMAIN=$(echo "${DOMAIN}" | xargs)  # trim whitespace
  echo ""
  echo "  Fetching JWKS from https://${DOMAIN}/.well-known/jwks.json ..."
  JWKS_RESPONSE=$(curl -sf "https://${DOMAIN}/.well-known/jwks.json" 2>/dev/null || echo "")

  if [ -n "${JWKS_RESPONSE}" ] && echo "${JWKS_RESPONSE}" | jq -e '.keys[0]' > /dev/null 2>&1; then
    KEY_KID=$(echo "${JWKS_RESPONSE}" | jq -r '.keys[0].kid')
    X5C=$(echo "${JWKS_RESPONSE}" | jq -r '.keys[0].x5c[0]')

    if [ -n "${X5C}" ] && [ "${X5C}" != "null" ]; then
      RSA_PUBLIC_KEY=$(printf '%s\n' \
        "-----BEGIN CERTIFICATE-----" "${X5C}" "-----END CERTIFICATE-----" \
        | openssl x509 -pubkey -noout 2>/dev/null)

      if [ -z "${RSA_PUBLIC_KEY}" ]; then
        echo "  FAIL: Could not extract public key for ${DOMAIN} via openssl."
      else
        echo "  Auth0 tenant: ${DOMAIN} (kid: ${KEY_KID})"
        kong_post "/consumers/auth0-users/jwt" '{
          "algorithm": "RS256",
          "key": "https://'"${DOMAIN}"'/",
          "rsa_public_key": "'"${RSA_PUBLIC_KEY}"'"
        }'
      fi
    else
      echo "  WARN: Could not extract x5c from ${DOMAIN} JWKS."
    fi
  else
    echo "  WARN: Could not fetch JWKS from ${DOMAIN}. Configure manually:"
    echo "    1. Download PEM from https://${DOMAIN}/pem"
    echo "    2. POST /consumers/auth0-users/jwt with algorithm=RS256, key=https://${DOMAIN}/, rsa_public_key=<pem>"
  fi
done

# JWT plugin on each service — validates signature + expiry, NOT audience/scopes
# Audience/scope validation stays in the upstream services where business context exists

kong_post "/services/athena-service/plugins" '{
  "name": "jwt",
  "config": {
    "uri_param_names": [],
    "cookie_names": [],
    "header_names": ["Authorization"],
    "claims_to_verify": ["exp"],
    "anonymous": "'"${ANON_CONSUMER_ID}"'",
    "run_on_preflight": false
  }
}'

kong_post "/services/oracle-service/plugins" '{
  "name": "jwt",
  "config": {
    "uri_param_names": [],
    "cookie_names": [],
    "header_names": ["Authorization"],
    "claims_to_verify": ["exp"],
    "anonymous": "'"${ANON_CONSUMER_ID}"'",
    "run_on_preflight": false
  }
}'

kong_post "/services/agencyheight-service/plugins" '{
  "name": "jwt",
  "config": {
    "uri_param_names": [],
    "cookie_names": [],
    "header_names": ["Authorization"],
    "claims_to_verify": ["exp"],
    "anonymous": "'"${ANON_CONSUMER_ID}"'",
    "run_on_preflight": false
  }
}'

# --- Step 6c: Request termination for anonymous on EACH authenticated service ---
# Applied per-service (not globally) so that health routes on separate services
# are not affected. A global consumer-scoped plugin cannot be overridden at
# the route level — per-service scoping avoids this problem.

for svc in athena-service oracle-service agencyheight-service; do
  kong_post "/services/${svc}/plugins" '{
    "name": "request-termination",
    "consumer": { "id": "'"${ANON_CONSUMER_ID}"'" },
    "config": {
      "status_code": 401,
      "content_type": "application/json",
      "body": "{\"error\":\"unauthorized\",\"message\":\"Valid API key or JWT token required\"}"
    }
  }'
done

echo ""
echo "==> Generate API keys for consumers:"
echo "    curl -X POST ${KONG_ADMIN}/consumers/internal-services/key-auth"
echo "    curl -X POST ${KONG_ADMIN}/consumers/saas-integrations/key-auth"
echo ""

# =============================================================================
# 7. HEALTH CHECK ROUTES (unauthenticated)
# =============================================================================
# Health routes are on separate services that have NO auth plugins.
# This avoids the need to override service-level plugins at the route level,
# which doesn't work for consumer-scoped plugins.
# =============================================================================

echo ""
echo "==> Registering health services and routes (unauthenticated)..."

# Create health services (same upstream, no auth plugins)
kong_put "/services/athena-health-service" '{
  "name": "athena-health-service",
  "protocol": "'"${UPSTREAM_PROTOCOL}"'",
  "host": "'"${ATHENA_HOST}"'",
  "port": '"${ATHENA_PORT}"',
  "retries": 3,
  "connect_timeout": 5000,
  "write_timeout": 10000,
  "read_timeout": 10000
}'

kong_put "/services/oracle-health-service" '{
  "name": "oracle-health-service",
  "protocol": "'"${UPSTREAM_PROTOCOL}"'",
  "host": "'"${ORACLE_HOST}"'",
  "port": '"${ORACLE_PORT}"',
  "retries": 3,
  "connect_timeout": 5000,
  "write_timeout": 10000,
  "read_timeout": 10000
}'

# Health routes on unauthenticated services (longer path matches first in Kong)
kong_put "/services/athena-health-service/routes/athena-health" '{
  "name": "athena-health",
  "paths": ["/athena/health"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

kong_put "/services/oracle-health-service/routes/oracle-health" '{
  "name": "oracle-health",
  "paths": ["/oracle/health"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# --- AgencyHeight public routes (no auth required) ---
# These routes are on agencyheight-public-service which has NO auth plugins.
# They use strip_path: false with longer paths so Kong matches them before the
# main /agencyheight route. A pre-function plugin on the public service strips
# the /agencyheight prefix so upstream receives the correct path.
#
# Path flow:
#   /agencyheight/actuator/health → pre-function strips /agencyheight → /actuator/health ✓
#   /agencyheight/api/v1/auth/register → pre-function strips /agencyheight → /api/v1/auth/register ✓

# AgencyHeight public: rate limiting (stricter for public/unauthenticated)
kong_post "/services/agencyheight-public-service/plugins" '{
  "name": "rate-limiting",
  "config": {
    "minute": 100,
    "hour": 2000,
    "policy": "local",
    "fault_tolerant": true
  }
}'

# AgencyHeight public: CORS for SPA clients + Auth0 Classic Login
# NOTE: wildcard *.agencyheight.com alone may not work on all Kong versions.
# Include explicit origins for each environment alongside the wildcard.
kong_delete_plugin "agencyheight-public-service" "cors"
kong_post "/services/agencyheight-public-service/plugins" '{
  "name": "cors",
  "config": {
    "origins": ["https://*.agencyheight.com", "https://dev.agents.agencyheight.com", "https://staging.agents.agencyheight.com", "https://agents.agencyheight.com", "https://agencyheight.com", "http://localhost:3000"'"${_CORS_AUTH0}"'],
    "methods": ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    "headers": ["Authorization", "Content-Type", "X-API-Key", "X-Request-ID", "X-Timezone", "Cache-Control", "Idempotency-Key"],
    "exposed_headers": ["X-Request-ID"],
    "credentials": true,
    "max_age": 3600
  }
}'

# Pre-function plugin strips /agencyheight prefix on the public service
kong_post "/services/agencyheight-public-service/plugins" '{
  "name": "pre-function",
  "config": {
    "access": [
      "local uri = ngx.var.uri; if uri and uri:sub(1, 13) == \"/agencyheight\" then local p = uri:sub(14); if p == \"\" then p = \"/\" end; kong.service.request.set_path(p) end"
    ]
  }
}'

# Health check — ALB needs this without auth
kong_put "/services/agencyheight-public-service/routes/agencyheight-health" '{
  "name": "agencyheight-health",
  "paths": ["/agencyheight/actuator"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# Public auth routes (registration, password reset, verification, etc.)
kong_put "/services/agencyheight-public-service/routes/agencyheight-public-auth" '{
  "name": "agencyheight-public-auth",
  "paths": ["/agencyheight/api/v1/auth"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# Public billing plans
kong_put "/services/agencyheight-public-service/routes/agencyheight-public-billing" '{
  "name": "agencyheight-public-billing",
  "paths": ["/agencyheight/api/v1/billing/plans"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# Stripe webhook (public — Stripe verifies its own signature)
kong_put "/services/agencyheight-public-service/routes/agencyheight-stripe-webhook" '{
  "name": "agencyheight-stripe-webhook",
  "paths": ["/agencyheight/api/v1/stripe/webhook"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# Public assets
kong_put "/services/agencyheight-public-service/routes/agencyheight-public-assets" '{
  "name": "agencyheight-public-assets",
  "paths": ["/agencyheight/public"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# Short URL redirect route (via /agencyheight prefix — standard API path)
kong_put "/services/agencyheight-public-service/routes/agencyheight-short-url" '{
  "name": "agencyheight-short-url",
  "paths": ["/agencyheight/r"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# Top-level /r route (direct access — for short URL domain later)
kong_put "/services/agencyheight-public-service/routes/short-url-direct" '{
  "name": "short-url-direct",
  "paths": ["/r"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# Top-level /public route (Precis webhook calls without /agencyheight prefix)
kong_put "/services/agencyheight-public-service/routes/public-direct" '{
  "name": "public-direct",
  "paths": ["/public"],
  "strip_path": false,
  "protocols": ["http", "https"]
}'

# Short URL host-based route: d.aght.us/{shortCode} → /r/{shortCode}
SHORT_URL_HOST="${SHORT_URL_HOST:-}"
if [ -n "${SHORT_URL_HOST}" ]; then
  echo ""
  echo "==> Configuring short URL host route for ${SHORT_URL_HOST}..."

  kong_put "/services/agencyheight-public-service/routes/short-url-host-route" '{
    "name": "short-url-host-route",
    "hosts": ["'"${SHORT_URL_HOST}"'"],
    "paths": ["/"],
    "strip_path": false,
    "protocols": ["http", "https"]
  }'

  # Route-level pre-function: prepend /r to path (overrides service-level pre-function)
  kong_delete_plugin_on_route "short-url-host-route" "pre-function"
  kong_post "/routes/short-url-host-route/plugins" '{
    "name": "pre-function",
    "config": {
      "access": ["local uri = ngx.var.uri; kong.service.request.set_path(\"/r\" .. uri)"]
    }
  }'

  echo "    ${SHORT_URL_HOST}/{code} → backend /r/{code}"
fi

echo ""
echo "==> Kong configuration complete!"
echo ""
echo "Verify:"
echo "  curl -s ${KONG_ADMIN}/services | jq '.data[].name'"
echo "  curl -s ${KONG_ADMIN}/routes   | jq '.data[].name'"
echo "  curl -s ${KONG_ADMIN}/plugins  | jq '.data[].name'"
echo ""
echo "Test auth flows:"
echo "  # Health (no auth):     curl https://<kong-proxy>/athena/health/ready"
echo "  #                       curl https://<kong-proxy>/oracle/health/live"
echo "  #                       curl https://<kong-proxy>/agencyheight/actuator/health"
echo "  # API key:              curl -H 'X-API-Key: <key>' https://<kong-proxy>/athena/v1/enrich"
echo "  # JWT (end user):       curl -H 'Authorization: Bearer <token>' https://<kong-proxy>/oracle/v1/agents"
echo "  # AgencyHeight public:  curl https://<kong-proxy>/agencyheight/api/v1/billing/plans"
echo "  # AgencyHeight auth:    curl -H 'Authorization: Bearer <token>' https://<kong-proxy>/agencyheight/api/v1/crm/accounts"

#!/usr/bin/env bash
# =============================================================================
# Auth0 JWKS Rotation — Update Kong JWT Credentials
# =============================================================================
# Fetches the current JWKS from Auth0 and compares against the JWT credential
# registered in Kong. If the signing key has rotated, updates Kong automatically.
#
# Usage:
#   ./rotate-jwks.sh <KONG_ADMIN_URL>
#
# Examples:
#   ./rotate-jwks.sh http://localhost:8001
#   ./rotate-jwks.sh https://staging.kong-admin.joinhobnob.com
#
# Environment variables:
#   AUTH0_DOMAIN  — Auth0 tenant domain (default: renegade.us.auth0.com)
#
# Can be scheduled via:
#   - AWS EventBridge + Lambda (recommended for production)
#   - Cron job on a bastion host
#   - Manual execution after Auth0 key rotation notification
# =============================================================================

set -euo pipefail

KONG_ADMIN="${1:?Usage: $0 <KONG_ADMIN_URL>}"
AUTH0_DOMAIN="${AUTH0_DOMAIN:-renegade.us.auth0.com}"
CONSUMER="auth0-users"
JWKS_URL="https://${AUTH0_DOMAIN}/.well-known/jwks.json"

echo "==> Checking Auth0 JWKS for key rotation..."
echo "    Auth0 Domain: ${AUTH0_DOMAIN}"
echo "    JWKS URL: ${JWKS_URL}"
echo "    Kong Admin: ${KONG_ADMIN}"
echo ""

# --- Step 1: Fetch current JWKS from Auth0 ---

JWKS_RESPONSE=$(curl -sf "${JWKS_URL}" 2>/dev/null || echo "")
if [ -z "${JWKS_RESPONSE}" ]; then
  echo "ERROR: Could not fetch JWKS from ${JWKS_URL}"
  exit 1
fi

AUTH0_KID=$(echo "${JWKS_RESPONSE}" | jq -r '.keys[0].kid')
AUTH0_X5C=$(echo "${JWKS_RESPONSE}" | jq -r '.keys[0].x5c[0]')

if [ -z "${AUTH0_KID}" ] || [ "${AUTH0_KID}" = "null" ]; then
  echo "ERROR: No key ID (kid) found in JWKS response."
  exit 1
fi

echo "    Auth0 current key kid: ${AUTH0_KID}"

# --- Step 2: Fetch current JWT credential from Kong ---

KONG_JWT_RESPONSE=$(curl -sf "${KONG_ADMIN}/consumers/${CONSUMER}/jwt" 2>/dev/null || echo "")
if [ -z "${KONG_JWT_RESPONSE}" ]; then
  echo "ERROR: Could not fetch JWT credentials from Kong for consumer '${CONSUMER}'."
  echo "       Consumer may not exist. Run setup-services.sh first."
  exit 1
fi

CREDENTIAL_COUNT=$(echo "${KONG_JWT_RESPONSE}" | jq -r '.data | length')

if [ "${CREDENTIAL_COUNT}" = "0" ]; then
  echo "    No JWT credentials found in Kong. Registering new key..."
  NEEDS_UPDATE="true"
  EXISTING_CREDENTIAL_ID=""
else
  # Kong's jwt plugin uses the 'key' field as the issuer identifier.
  # We set it to the Auth0 issuer URL during setup-services.sh.
  EXISTING_CREDENTIAL_ID=$(echo "${KONG_JWT_RESPONSE}" | jq -r '.data[0].id')
  KONG_RSA_KEY=$(echo "${KONG_JWT_RESPONSE}" | jq -r '.data[0].rsa_public_key')

  # Compare the x5c certificate — if Auth0 rotated, the cert will differ.
  if echo "${KONG_RSA_KEY}" | grep -q "${AUTH0_X5C}"; then
    echo "    Kong JWT credential matches Auth0 key. No rotation needed."
    NEEDS_UPDATE="false"
  else
    echo "    Key mismatch detected! Auth0 has rotated signing keys."
    NEEDS_UPDATE="true"
  fi
fi

# --- Step 3: Update Kong JWT credential if needed ---

if [ "${NEEDS_UPDATE}" = "true" ]; then
  if [ -z "${AUTH0_X5C}" ] || [ "${AUTH0_X5C}" = "null" ]; then
    echo "ERROR: Could not extract x5c certificate from JWKS."
    echo "       Download PEM manually: https://${AUTH0_DOMAIN}/pem"
    exit 1
  fi

  RSA_PUBLIC_KEY="-----BEGIN CERTIFICATE-----\n${AUTH0_X5C}\n-----END CERTIFICATE-----"

  # Delete old credential if it exists
  if [ -n "${EXISTING_CREDENTIAL_ID}" ]; then
    echo "    Deleting old JWT credential (${EXISTING_CREDENTIAL_ID})..."
    curl -sf -X DELETE "${KONG_ADMIN}/consumers/${CONSUMER}/jwt/${EXISTING_CREDENTIAL_ID}" > /dev/null
  fi

  # Register new credential
  echo "    Registering new JWT credential with kid: ${AUTH0_KID}..."
  STATUS=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    "${KONG_ADMIN}/consumers/${CONSUMER}/jwt" \
    -H "Content-Type: application/json" \
    -d '{
      "algorithm": "RS256",
      "key": "https://'"${AUTH0_DOMAIN}"'/",
      "rsa_public_key": "'"$(printf '%b' "${RSA_PUBLIC_KEY}")"'"
    }')

  if [[ "${STATUS}" =~ ^(200|201|409)$ ]]; then
    echo ""
    echo "==> JWT credential updated successfully!"
    echo "    Auth0 kid: ${AUTH0_KID}"
    echo "    Kong consumer: ${CONSUMER}"
  else
    echo ""
    echo "ERROR: Failed to register JWT credential (HTTP ${STATUS})."
    echo "       Check Kong Admin API logs for details."
    exit 1
  fi
else
  echo ""
  echo "==> No action needed. Keys are in sync."
fi

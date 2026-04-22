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

# --- Step 1b: Extract RSA public key from x5c certificate ---
# Kong 3.9 requires the RSA public key, not the raw x5c certificate.

if [ -z "${AUTH0_X5C}" ] || [ "${AUTH0_X5C}" = "null" ]; then
  echo "ERROR: Could not extract x5c certificate from JWKS."
  echo "       Download PEM manually: https://${AUTH0_DOMAIN}/pem"
  exit 1
fi

AUTH0_RSA_KEY=$(printf '%s\n' \
  "-----BEGIN CERTIFICATE-----" "${AUTH0_X5C}" "-----END CERTIFICATE-----" \
  | openssl x509 -pubkey -noout 2>/dev/null)

if [ -z "${AUTH0_RSA_KEY}" ]; then
  echo "ERROR: Could not extract RSA public key via openssl."
  exit 1
fi

echo "    Extracted RSA public key from x5c certificate."

# --- Step 2: Fetch current JWT credential from Kong ---

KONG_JWT_RESPONSE=$(curl -sf "${KONG_ADMIN}/consumers/${CONSUMER}/jwt" 2>/dev/null || echo "")
if [ -z "${KONG_JWT_RESPONSE}" ]; then
  echo "ERROR: Could not fetch JWT credentials from Kong for consumer '${CONSUMER}'."
  echo "       Consumer may not exist. Run setup-services.sh first."
  exit 1
fi

# Find credential matching this Auth0 issuer
ISSUER="https://${AUTH0_DOMAIN}/"
EXISTING_CREDENTIAL_ID=$(echo "${KONG_JWT_RESPONSE}" | jq -r --arg iss "${ISSUER}" '.data[] | select(.key == $iss) | .id' | head -1)
KONG_RSA_KEY=$(echo "${KONG_JWT_RESPONSE}" | jq -r --arg iss "${ISSUER}" '.data[] | select(.key == $iss) | .rsa_public_key' | head -1)

if [ -z "${EXISTING_CREDENTIAL_ID}" ]; then
  echo "    No JWT credential found for issuer ${ISSUER}. Registering new key..."
  NEEDS_UPDATE="true"
else
  # Compare RSA public keys (normalize whitespace for comparison)
  AUTH0_KEY_NORM=$(echo "${AUTH0_RSA_KEY}" | tr -d '[:space:]')
  KONG_KEY_NORM=$(echo "${KONG_RSA_KEY}" | tr -d '[:space:]')

  if [ "${AUTH0_KEY_NORM}" = "${KONG_KEY_NORM}" ]; then
    echo "    Kong JWT credential matches Auth0 key. No rotation needed."
    NEEDS_UPDATE="false"
  else
    echo "    Key mismatch detected! Auth0 has rotated signing keys."
    NEEDS_UPDATE="true"
  fi
fi

# --- Step 3: Update Kong JWT credential if needed ---

if [ "${NEEDS_UPDATE}" = "true" ]; then
  # Delete old credential if it exists
  if [ -n "${EXISTING_CREDENTIAL_ID}" ]; then
    echo "    Deleting old JWT credential (${EXISTING_CREDENTIAL_ID})..."
    curl -sf -X DELETE "${KONG_ADMIN}/consumers/${CONSUMER}/jwt/${EXISTING_CREDENTIAL_ID}" > /dev/null
  fi

  # Register new credential using jq for proper JSON escaping
  echo "    Registering new JWT credential with kid: ${AUTH0_KID}..."
  PAYLOAD=$(jq -n \
    --arg alg "RS256" \
    --arg key "${ISSUER}" \
    --arg rsa "${AUTH0_RSA_KEY}" \
    '{algorithm: $alg, key: $key, rsa_public_key: $rsa}')

  STATUS=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    "${KONG_ADMIN}/consumers/${CONSUMER}/jwt" \
    -H "Content-Type: application/json" \
    -d "${PAYLOAD}")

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

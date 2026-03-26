# Kong API Gateway — Architecture & Implementation Guide

## Table of Contents
1. [Architecture Overview](#architecture-overview)
2. [Architecture Diagram](#architecture-diagram)
3. [Assumptions & Decisions](#assumptions--decisions)
4. [Phase 1 — Initial Setup](#phase-1--initial-setup)
5. [Phase 2 — Migration Plan](#phase-2--migration-plan)
6. [Security Architecture](#security-architecture)
7. [Observability](#observability)
8. [SaaS Integration Patterns](#saas-integration-patterns)
9. [Disaster Recovery & Rollback](#disaster-recovery--rollback)
10. [Pitfalls to Avoid](#pitfalls-to-avoid)

---

## Architecture Overview

### Current State
- Microservices deployed on **ECS Fargate** in a shared cluster
- Traffic routed through a **shared ALB** (`hn-alb-staging` / `hn-alb-production`) with path-based listener rules
- DNS via **Route53** → `hn-alb-*` (e.g. `staging.api.joinhobnob.com` → `hn-alb-staging`)
- Auth via **Auth0 JWT** (per-service)
- Three services behind the gateway: **Athena** (port 8099, `/athena/*`), **Oracle** (port 8098, `/oracle/*`), and **AgencyHeight Platform** (port 8080, `/api/v1/*`)

### Target State
- **Kong API Gateway** (DB mode, PostgreSQL) deployed on ECS Fargate
- Kong acts as the single entry point for all API traffic
- Kong's upstream targets point to `hn-alb-*` (Phase 1) — no changes to existing services
- Split ALB architecture: **public Kong proxy ALB** + **private Kong admin ALB**
- Centralized authentication, rate limiting, logging, CORS, and routing
- Gradual migration of existing DNS from `hn-alb-*` → Kong proxy ALB via Route53 weighted routing
- Three environments: **dev**, **staging**, **production**

---

## Architecture Diagram

### Phase 1 — Kong sits in front of the existing ALB

```
                             Route53
    ┌────────────────────────────────────────────────────────────────┐
    │  staging.api.joinhobnob.com    → hn-alb-staging  (existing)   │
    │  staging.api-gw.joinhobnob.com → Kong Proxy ALB  (new)        │
    │  staging.kong-admin.joinhobnob.com → Kong Admin ALB (internal) │
    └──────────┬──────────────────────────┬──────────────────────────┘
               │                          │
  ┌────────────▼────────────┐  ┌──────────▼──────────────┐
  │  Existing consumers     │  │  New/migrated consumers  │
  │  (unchanged, still hit  │  │  (hit Kong gateway)      │
  │   hn-alb directly)      │  │                          │
  └────────────┬────────────┘  └──────────┬──────────────┘
               │                          │
               │               ┌──────────▼──────────────┐
               │               │  Kong Proxy ALB          │
               │               │  (internet-facing)       │
               │               │  HTTPS :443, TLS 1.3     │
               │               └──────────┬──────────────┘
               │                          │
               │               ┌──────────▼──────────────┐
               │               │  ECS: Kong Gateway       │
               │               │  kong:3.9                │
               │               │  :8000 proxy             │
               │               │  :8001 admin             │  ←── Kong Admin ALB
               │               │  :8100 status            │      (internal only)
               │               │                          │
               │               │  Plugins: key-auth, jwt, │
               │               │  rate-limiting, cors,    │
               │               │  pre-function, etc.      │
               │               └──────────┬──────────────┘
               │                          │
               │                          │  Kong upstream target:
               │                          │  HTTPS → hn-alb-staging:443
               │                          │  (path routing handled by ALB)
               │                          │
               │               ┌──────────▼──────────────┐
               └──────────────▶│  hn-alb-staging          │
                               │  (existing shared ALB)   │
                               │                          │
                               │  Listener rules:         │
                               │  /api/v1/* → ah-tg       │
                               │  /athena/* → athena-tg   │
                               │  /oracle/* → oracle-tg   │
                               └──────────┬──────────────┘
                                          │
            ┌──────────────┬──────────────┼──────────────────────┐
            │              │              │                      │
  ┌─────────▼────────┐  ┌─▼────────────────┐  ┌────────────▼────────┐
  │  AgencyHeight    │  │  Athena (ECS)     │  │  Oracle (ECS)       │
  │  (ECS) :8080     │  │  :8099            │  │  :8098              │
  │  /api/v1/*       │  │  /athena/*        │  │  /oracle/*          │
  └──────────────────┘  └──────────────────┘  └─────────────────────┘

                               ┌─────────────────────┐
  Kong config DB:              │  RDS PostgreSQL      │
                               │  (Multi-AZ in prod)  │
                               │  Secrets Manager     │
                               └─────────────────────┘
```

### Phase 2 — After full migration, hn-alb is bypassed

```
                             Route53
    ┌────────────────────────────────────────────────────────────────┐
    │  api.joinhobnob.com → Kong Proxy ALB                          │
    │  (hn-alb-production decommissioned or internal-only fallback) │
    └──────────────────────────┬─────────────────────────────────────┘
                               │
                    ┌──────────▼──────────────┐
                    │  Kong Proxy ALB          │
                    └──────────┬──────────────┘
                               │
                    ┌──────────▼──────────────┐
                    │  Kong Gateway (ECS)      │
                    └──────────┬──────────────┘
                               │
      ┌──────────────────┼──────────────────┐
      │                  │                  │
      ▼                  ▼                  ▼
┌─────────────┐  ┌──────────────┐  ┌──────────────┐
│AgencyHeight │  │ Athena (ECS) │  │ Oracle (ECS) │
│(ECS) direct │  │ direct or    │  │ direct or    │
│or Svc Disc. │  │ Svc Discovery│  │ Svc Discovery│
└─────────────┘  └──────────────┘  └──────────────┘
```

### Key Architectural Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Kong mode | DB mode (PostgreSQL) | Dynamic config via Admin API, multi-node consistency |
| Kong ALB | Dedicated ALBs (not shared with hn-alb) | Isolate gateway traffic; hn-alb stays untouched during rollout |
| Admin API | Internal ALB only | Admin API must never be internet-exposed |
| Upstream target (Phase 1) | `hn-alb-staging` / `hn-alb-production` on HTTPS :443 | Zero changes to existing services — Kong uses existing ALB path routing |
| Upstream target (Phase 2) | ECS Service Discovery (optional optimization) | Removes extra ALB hop, lower latency |
| Auth strategy | Layered: Kong validates API key OR JWT signature; services validate audience/scopes/claims | Defense in depth — gateway rejects bad tokens early, services own authorization |
| Migration strategy | Route53 weighted DNS cutover | Zero-downtime, gradual, rollback-safe |

---

## Assumptions & Decisions

### Kong Facing
- **Split setup**: Internet-facing proxy ALB for external consumers + internal admin ALB
- The proxy ALB can also be set to `internal = true` for purely internal gateway use
- Kong's ALB is **separate from `hn-alb-*`** — they coexist during migration

### Existing ALB (`hn-alb-*`)
- `hn-alb-staging` and `hn-alb-production` are the existing shared ALBs behind `api.joinhobnob.com`
- All current services (including Athena and Oracle) have **listener rules on hn-alb** with path-based routing
- **hn-alb stays untouched** during Phase 1 — Kong targets it as an upstream
- During Phase 2, services are gradually moved off hn-alb as Kong takes over DNS
- After full migration, hn-alb can be decommissioned or kept as an internal-only fallback

### Upstream Services
- Athena, Oracle, and AgencyHeight have their own **target groups** on `hn-alb-*` (`/athena/*`, `/oracle/*`, `/api/v1/*`)
- In Phase 1, Kong targets `hn-alb-*` on HTTPS :443 — the ALB path-routes to the correct target group
- This means the request path is: Client → Kong ALB → Kong → hn-alb → ECS task (two ALB hops)
- This extra hop is acceptable for Phase 1; optimize later with ECS Service Discovery if latency matters

### AgencyHeight Platform
- Exposed via Kong under the `/agencyheight` prefix with `strip_path: true`
- Two Kong services handle routing:
  - **`agencyheight-service`** — Authenticated routes. `strip_path: true` strips `/agencyheight`, upstream receives `/api/v1/...`
  - **`agencyheight-public-service`** — Public routes (health, auth, billing, Stripe webhook). Uses `strip_path: false` with a `pre-function` Lua plugin that strips the `/agencyheight` prefix before forwarding
- Public routes are needed because Kong's global `request-termination` plugin would reject unauthenticated requests. The public service has no auth plugins.
- CORS plugin applied at the service level: origins `agencyheight.com`, `forms.agencyheight.com`, `localhost:3000`
- AgencyHeight's internal Auth0 (Spring Security) validates audience, scopes, RBAC roles, and extracts tenant context — Kong does not replace this

### Auth0
- Auth0 JWT validation is **split between Kong and services**
- Kong validates token **signature + expiry** (authentication) — rejects invalid/expired tokens early
- Services validate **audience + scopes + claims** (authorization) — each service has its own AUTH0_AUDIENCE
- Internal service-to-service calls use API keys (no JWT), so services skip Auth0 validation for those
- This avoids needing Kong Enterprise's OIDC plugin while preserving defense in depth

**Multi-tenant Auth0 support:** Services may use different Auth0 tenants across environments (e.g., `agencyheight-dev.us.auth0.com` for local/dev, `renegade.us.auth0.com` for staging/production). Kong handles this by registering a **JWT credential per tenant** on the `auth0-users` consumer. The `jwt` plugin matches the token's `iss` claim to the right credential's `key` field.

```bash
# Register credentials for multiple tenants:
AUTH0_DOMAINS=renegade.us.auth0.com,agencyheight-dev.us.auth0.com \
  ./config/setup-services.sh <KONG_ADMIN_URL>
```

Each tenant's JWKS is fetched independently, and its public key is stored as a separate credential. Tokens from **any** registered tenant pass Kong's signature validation — the upstream service then validates the audience to ensure the token was intended for it.

### SaaS Services
- SaaS services (EZLynx, etc.) are **downstream consumers** — they call our APIs
- They will be given Kong **consumer API keys** with per-consumer rate limits
- SaaS services are NOT upstream targets proxied by Kong

---

## Phase 1 — Initial Setup

### Step-by-Step Deployment

#### 1. Create S3 Backend for Terraform State

```bash
aws s3api create-bucket \
  --bucket kong-tfstate-108362741642 \
  --region us-east-1
aws s3api put-bucket-versioning \
  --bucket kong-tfstate-108362741642 \
  --versioning-configuration Status=Enabled
```

#### 2. Deploy Infrastructure (Staging First)

```bash
cd kong/terraform/environments/staging
cp terraform.tfvars.example terraform.tfvars
# Fill in real values — including existing_alb_security_group_id from hn-alb-staging

terraform init
terraform plan -out=plan.tfplan
terraform apply plan.tfplan
```

#### 2a. Allow Kong → hn-alb-staging (one-time SG rule)

Kong needs to reach `hn-alb-staging` on HTTPS :443. The Terraform creates an egress rule on Kong's SG,
but you also need an **inbound rule on hn-alb-staging's SG** allowing traffic from Kong:

```bash
# Get Kong gateway SG ID from Terraform output (or AWS console)
KONG_GW_SG=$(cd kong/terraform/environments/staging && terraform output -raw kong_gateway_sg_id 2>/dev/null)

# Get hn-alb-staging SG ID
HN_ALB_SG=$(aws elbv2 describe-load-balancers --names hn-alb-staging \
  --query 'LoadBalancers[0].SecurityGroups[0]' --output text)

# Add inbound rule: hn-alb-staging allows HTTPS from Kong gateway tasks
aws ec2 authorize-security-group-ingress \
  --group-id "${HN_ALB_SG}" \
  --protocol tcp \
  --port 443 \
  --source-group "${KONG_GW_SG}" \
  --description "Allow HTTPS from Kong gateway"
```

> **If you manage hn-alb's SG in Terraform elsewhere**, add this rule there instead of via CLI.
> This is a one-time setup per environment.

#### 3. Run Kong Migrations

```bash
# First-time bootstrap
./kong/scripts/run-migrations.sh staging

# For subsequent Kong version upgrades
./kong/scripts/run-migrations.sh staging up
```

#### 4. Verify Kong is Healthy

```bash
KONG_ADMIN="https://staging.kong-admin.joinhobnob.com"

curl -s "${KONG_ADMIN}/status" | jq .
# Expected: {"database":{"reachable":true},"server":{"connections_active":...}}
```

#### 5. Register All Services (Athena, Oracle, AgencyHeight)

```bash
# Get the DNS name of the existing shared ALB (hn-alb-staging)
HN_ALB_DNS=$(aws elbv2 describe-load-balancers \
  --names hn-alb-staging \
  --query 'LoadBalancers[0].DNSName' \
  --output text)

# Kong targets the existing ALB on HTTPS :443.
# The ALB's path-based listener rules route /athena/*, /oracle/*, and /api/v1/*
# to the correct target groups. No changes to hn-alb required.
export UPSTREAM_ALB_HOST="${HN_ALB_DNS}"

./kong/config/setup-services.sh "${KONG_ADMIN}"
```

This registers:
- **athena-service** at `/athena` (strip_path: false)
- **oracle-service** at `/oracle` (strip_path: false)
- **agencyheight-service** at `/agencyheight` (strip_path: true → upstream gets `/api/v1/...`)
- **agencyheight-public-service** for health/public routes (no auth, pre-function strips prefix)

#### 6. Test End-to-End

```bash
KONG_PROXY="https://staging.api-gw.joinhobnob.com"

# Health checks (no auth required)
curl -v "${KONG_PROXY}/athena/health/ready"
curl -v "${KONG_PROXY}/oracle/health/live"
curl -v "${KONG_PROXY}/agencyheight/actuator/health"

# Public AgencyHeight routes (no auth required)
curl -v "${KONG_PROXY}/agencyheight/api/v1/billing/plans"

# Authenticated request (requires API key)
API_KEY=$(curl -s "${KONG_ADMIN}/consumers/internal-services/key-auth" | jq -r '.data[0].key')
curl -v -H "X-API-Key: ${API_KEY}" "${KONG_PROXY}/athena/v1/enrich"

# JWT auth (end user accessing AgencyHeight)
curl -v -H "Authorization: Bearer <auth0-token>" \
  "${KONG_PROXY}/agencyheight/api/v1/crm/accounts"

# Unauthenticated → 401
curl -v "${KONG_PROXY}/agencyheight/api/v1/crm/accounts"
```

#### 7. Update Consuming Services

Existing services that need to call Athena/Oracle should update their configuration:

```
# Before (direct ALB):
ATHENA_BASE_URL=https://staging.api.joinhobnob.com/athena

# After (via Kong):
ATHENA_BASE_URL=https://staging.api-gw.joinhobnob.com/athena
# + Add header: X-API-Key: <their-api-key>
```

For AgencyHeight frontend (Next.js SPA):
```
# Update NEXT_PUBLIC_API_URL in agency-next:
NEXT_PUBLIC_API_URL=https://staging.api-gw.joinhobnob.com/agencyheight/api/v1
```

For AgencyHeight calling Oracle (M2M):
```
# AgencyHeight → Oracle via Kong with API key:
ORACLE_BASE_URL=https://staging.api-gw.joinhobnob.com/oracle
# + Add header: X-API-Key: <agencyheight-service-key>
```

---

## Phase 2 — Migration Plan

### Strategy: Route53 Weighted DNS Cutover

For each existing service behind the shared ALB:

```
┌─────────────┐     ┌──────────────┐
│   Client     │────▶│   Route53    │
└─────────────┘     │  Weighted    │
                    │  Records     │
                    └──────┬───────┘
                           │
              ┌────────────┼────────────┐
              │ Weight: 90              │ Weight: 10
              ▼                         ▼
    ┌─────────────────┐      ┌──────────────────┐
    │  Existing ALB    │      │  Kong Proxy ALB   │
    │  (direct)        │      │  (via Kong)       │
    └─────────────────┘      └──────────────────┘
```

### Per-Service Migration Runbook

1. **Register in Kong** — Use `migrate-existing-services.sh` with a service config JSON
2. **Validate via Kong** — Test using Kong proxy domain directly
3. **Canary (weight=0)** — Add Route53 weighted record pointing to Kong ALB with weight 0
4. **10% traffic** — Set Kong weight to 10, existing to 90. Monitor for 30 min.
5. **50% traffic** — Set Kong weight to 50, existing to 50. Monitor for 1 hour.
6. **100% traffic** — Set Kong weight to 100, remove existing weighted record.
7. **Cleanup** — Remove old ALB listener rule after 48-hour bake period.

### Service Config File Example

```json
{
  "name": "billing-service",
  "host": "internal-shared-alb-xxx.us-east-1.elb.amazonaws.com",
  "port": 8080,
  "path": "/billing",
  "routes": ["/billing"],
  "rate_limit_minute": 200,
  "health_path": "/billing/health"
}
```

### Migration Order (Recommended)

1. **Athena** (Phase 1 — already registered)
2. **Oracle** (Phase 1 — already registered)
3. **AgencyHeight Platform** (Phase 1 — registered with `/agencyheight` prefix)
4. Low-traffic internal services (lowest risk)
5. Medium-traffic services
6. High-traffic / critical path services (last)

---

## Security Architecture

### Layer 1: Network Security

| Component | Access |
|-----------|--------|
| Kong Proxy ALB | Internet-facing (HTTPS only, TLS 1.3) |
| Kong Admin ALB | Internal only (VPC CIDR) |
| Kong ECS Tasks | Private subnets, no public IP |
| RDS PostgreSQL | Private subnets, Kong SG only |

### Layer 2: Authentication (Layered — Kong + Services)

Auth is split between Kong (authentication) and upstream services (authorization):

```
┌───────────────────────────────────────────────────────────────────────┐
│                         KONG GATEWAY                                  │
│                                                                       │
│  key-auth plugin ──► API key valid?  ──YES──► forward to upstream     │
│       │                                                               │
│       NO (anonymous fallthrough)                                      │
│       │                                                               │
│  jwt plugin ──────► JWT signature    ──YES──► forward to upstream     │
│       │              + expiry valid?          (Authorization header    │
│       │                                       preserved for service)  │
│       NO (still anonymous)                                            │
│       │                                                               │
│  request-termination ──► 401 Unauthorized                             │
└───────────────────────────────────────────────────────────────────────┘

┌───────────────────────────────────────────────────────────────────────┐
│              UPSTREAM SERVICE (Athena / Oracle / AgencyHeight)         │
│                                                                       │
│  Auth0 middleware (keep existing) validates:                           │
│    ✓ audience  (each service has its own AUTH0_AUDIENCE)               │
│    ✓ scopes    (e.g. admin:all for Oracle scheduler endpoints)        │
│    ✓ claims    (extract user identity for business logic)             │
│    ✓ roles     (AgencyHeight: AGENT, AGENCY_OWNER, ADMIN via RBAC)   │
│    ✓ tenant    (AgencyHeight: agency_id, agent_id, subscription_tier)│
│                                                                       │
│  For internal calls (X-API-Key was valid at Kong):                    │
│    → No Authorization header present                                  │
│    → Service skips JWT validation (trusted internal traffic)          │
│    → Optionally check X-Consumer-Username header set by Kong          │
└───────────────────────────────────────────────────────────────────────┘
```

**Why this split:**

| Concern | Where | Why |
|---------|-------|-----|
| Is the token structurally valid? (signature, expiry) | Kong | Reject garbage early, save upstream compute |
| Is the audience correct? | Service | Athena and Oracle have different `AUTH0_AUDIENCE` values |
| Does the user have the right scopes? | Service | Business authorization decisions need service context |
| Which user is this? (claims extraction) | Service | Only the service knows how to map claims to domain objects |
| Is this an authorized internal service? | Kong | API key auth with `X-API-Key` header |

**Request flows by caller type:**

| Caller | Auth at Kong | Auth at Service |
|--------|-------------|-----------------|
| Internal microservice | `X-API-Key` → key-auth ✓ | Skipped (trusted, no Bearer token) |
| End user (browser/mobile) | `Authorization: Bearer` → jwt ✓ (signature + expiry) | Auth0 middleware ✓ (audience + scopes + claims) |
| SaaS partner (EZLynx) | `X-API-Key` → key-auth ✓ | Skipped (trusted partner) |
| Health check (ALB) | Routed to `*-health-service` (no auth plugins) → passes through | Service health endpoint (no auth) |
| No credentials | key-auth miss → jwt miss → request-termination → **401** | Never reached |

**SaaS Consumers (External Partners):**
- Separate Kong consumer per partner (`ezlynx`, `partner-x`)
- Each gets a unique API key
- Per-consumer rate limits enforce business agreements
- `acl` plugin can restrict which routes each partner accesses

### Health Check & Public Route Architecture

Each upstream has **two Kong services** — one authenticated, one unauthenticated — pointing to the same backend:

```
                        Kong Services
                             │
          ┌──────────────────┼──────────────────┐
          │                  │                   │
  ┌───────▼────────┐ ┌──────▼───────┐ ┌─────────▼──────────┐
  │ oracle-service  │ │ oracle-health│ │ agencyheight-      │
  │ (authenticated) │ │ -service     │ │ public-service     │
  │                 │ │ (no auth)    │ │ (no auth)          │
  │ key-auth ✓      │ │              │ │ pre-function ✓     │
  │ jwt ✓           │ │              │ │ (strips /agency-   │
  │ request-term ✓  │ │              │ │  height prefix)    │
  └───────┬─────────┘ └──────┬───────┘ └─────────┬──────────┘
          │                  │                    │
          ▼                  ▼                    ▼
    Same upstream       Same upstream       Same upstream
    (Oracle :8098)      (Oracle :8098)      (AH :8080)
```

**Why two services per upstream?**

The `request-termination` plugin is scoped to the anonymous consumer at the service level. When an unauthenticated request arrives:

1. `key-auth` finds no API key → falls through to anonymous consumer
2. `jwt` finds no Bearer token → still anonymous
3. `request-termination` fires on anonymous → **401 Unauthorized**

Health check probes from ALB carry no credentials, so they hit this same 401 wall. You cannot override a service+consumer scoped plugin at the route level — a route-level `enabled: false` creates a separate plugin instance rather than overriding the service-level one.

The solution: health routes live on a separate Kong service (`*-health-service`) that has **zero auth plugins**. Kong routes by longest prefix match, so `/oracle/health/live` matches `oracle-health-service` (prefix `/oracle/health`) before `oracle-service` (prefix `/oracle`).

| Kong Service | Auth plugins | Routes |
|-------------|-------------|--------|
| `athena-service` | key-auth, jwt, request-termination | `/athena` (all authenticated traffic) |
| `athena-health-service` | none | `/athena/health` (ALB probes) |
| `oracle-service` | key-auth, jwt, request-termination | `/oracle` (all authenticated traffic) |
| `oracle-health-service` | none | `/oracle/health` (ALB probes) |
| `agencyheight-service` | key-auth, jwt, request-termination | `/agencyheight` (all authenticated traffic) |
| `agencyheight-public-service` | none (+ pre-function, rate-limiting) | `/agencyheight/actuator`, `/agencyheight/api/v1/auth`, etc. |

### Layer 3: Rate Limiting

| Scope | Limit | Purpose |
|-------|-------|---------|
| Global | 120/min, 5000/hr | Default safety net |
| Athena | 300/min, 10000/hr | Enrichment can be bursty |
| Oracle | 60/min, 2000/hr | NIPR calls cost money |
| AgencyHeight (authenticated) | 1000/min, 30000/hr | Moderate — CRM/billing operations |
| AgencyHeight (public) | 100/min, 2000/hr | Stricter — unauthenticated endpoints |
| SaaS consumers | Per-consumer override | Business agreement limits |

### Layer 4: Active Plugins

The following plugins are configured by `setup-services.sh`:

**Global plugins:**
| Plugin | Purpose |
|--------|---------|
| `rate-limiting` | 120/min, 5000/hr default |
| `request-size-limiting` | 10 MB max payload |
| `correlation-id` | X-Request-ID header for distributed tracing |
| `file-log` | stdout → CloudWatch via awslogs driver |
| `response-transformer` | Strips `X-Powered-By` and `Server` headers |

**Per-service auth plugins** (applied to each authenticated service, NOT globally):
| Plugin | Scope | Purpose |
|--------|-------|---------|
| `key-auth` | per authenticated service | API key validation, anonymous fallthrough |
| `jwt` | per authenticated service | Auth0 JWT signature + expiry validation |
| `request-termination` | per authenticated service + anonymous consumer | 401 for unauthenticated requests |

> **Why per-service, not global?** The `request-termination` plugin is scoped to the anonymous consumer. If applied globally, it blocks ALL unauthenticated requests — including health checks. Applying it per-service means health routes on separate `*-health-service` services are unaffected. Route-level `enabled: false` overrides do not work for consumer-scoped plugins.

**AgencyHeight-specific plugins:**
| Plugin | Service | Purpose |
|--------|---------|---------|
| `cors` | agencyheight-service | Origins: agencyheight.com, forms.agencyheight.com, localhost:3000 |
| `pre-function` | agencyheight-public-service | Lua script strips `/agencyheight` prefix before forwarding |
| `rate-limiting` | agencyheight-public-service | 100/min for unauthenticated public routes |

### Layer 5: Additional Plugins (Enable as Needed)

```bash
# Bot detection
curl -X POST ${KONG_ADMIN}/plugins -d name=bot-detection

# ACL (restrict SaaS partners to specific services)
curl -X POST ${KONG_ADMIN}/services/oracle-service/plugins \
  -d name=acl \
  -d config.allow=internal,oracle-consumers
```

---

## Observability

### Logging Pipeline

```
Kong Container (stdout/stderr)
  → awslogs driver
  → CloudWatch Log Groups:
      /ecs/kong-{env}-gateway      (proxy + admin access/error logs)
      /ecs/kong-{env}-migrations   (migration job logs)
```

### Key Metrics to Monitor

| Metric | Source | Alert Threshold |
|--------|--------|----------------|
| Kong status | `/status` endpoint | `database.reachable = false` |
| Request latency (p99) | Kong logs / CloudWatch | > 500ms |
| 5xx error rate | ALB metrics | > 1% of requests |
| Active connections | Kong status | > 80% of worker_connections |
| CPU utilization | ECS metrics | > 70% (triggers autoscale) |
| RDS connections | RDS metrics | > 80% of max |
| RDS CPU | RDS metrics | > 70% |

### CloudWatch Dashboard (Recommended Widgets)

1. Kong proxy ALB request count + latency
2. Kong ECS CPU + memory utilization
3. Kong 4xx/5xx error rates
4. RDS connections + CPU
5. Per-service request breakdown (via file-log parsing)

### Structured Log Query (CloudWatch Insights)

```
fields @timestamp, @message
| filter @logStream like /gateway/
| parse @message '"request":{"uri":"*"' as uri
| parse @message '"response":{"status":*,' as status
| parse @message '"latencies":{"proxy":*,' as proxy_latency
| filter status >= 500
| sort @timestamp desc
| limit 50
```

---

## SaaS Integration Patterns

### Pattern: SaaS as Downstream Consumer

SaaS services (EZLynx, partners) consume our APIs through Kong:

```
EZLynx → HTTPS → Kong Proxy ALB → Kong (auth + rate limit) → Oracle/Athena
```

**Setup:**
```bash
# Create SaaS consumer
curl -X PUT ${KONG_ADMIN}/consumers/ezlynx \
  -d username=ezlynx -d custom_id=ezlynx

# Generate API key
curl -X POST ${KONG_ADMIN}/consumers/ezlynx/key-auth

# Set custom rate limit for this consumer
curl -X POST ${KONG_ADMIN}/consumers/ezlynx/plugins \
  -d name=rate-limiting \
  -d config.minute=30 \
  -d config.hour=500
```

### Pattern: SaaS as Upstream Target

If you need to proxy requests TO a SaaS API (e.g., for caching or rate limit protection):

```bash
curl -X PUT ${KONG_ADMIN}/services/ezlynx-api \
  -d name=ezlynx-api \
  -d protocol=https \
  -d host=api.ezlynx.com \
  -d port=443 \
  -d path=/

curl -X PUT ${KONG_ADMIN}/services/ezlynx-api/routes/ezlynx-route \
  -d name=ezlynx-route \
  -d paths[]=/ezlynx-proxy \
  -d strip_path=true
```

---

## Disaster Recovery & Rollback

### Kong Gateway Failure

If Kong becomes unhealthy, traffic stops flowing. Mitigation:

1. **ECS circuit breaker** auto-rolls back failed deployments
2. **Autoscaling** ensures minimum 2 tasks in production
3. **Rollback plan**: Revert Route53 records to point directly at service ALBs (bypassing Kong)

### RDS Failure

- **Multi-AZ** in production: automatic failover (< 60s)
- **Automated backups**: 14-day retention, point-in-time recovery
- Kong operates in a **degraded read-only mode** if DB is briefly unreachable (cached config)

### Kong Version Upgrade

```bash
# 1. Run migrations with new version
./scripts/run-migrations.sh production up

# 2. Update kong_image in terraform.tfvars
# 3. Apply (ECS rolls out new task definition)
terraform apply

# 4. If issues, revert terraform.tfvars and apply again
#    Old task definition still exists, ECS rolls back
```

---

## Pitfalls to Avoid

### Infrastructure
- **Never expose Kong Admin API to the internet** — always internal ALB with VPC CIDR restriction
- **Never skip migrations** — always run `kong migrations up` before deploying a new Kong version
- **Don't use `db.t4g.micro` in production** — start with `db.t4g.small` minimum for Kong PostgreSQL
- **Don't share the ALB** with other services — Kong needs its own ALB for clean DNS and routing

### Configuration
- **`strip_path` varies by service** — Athena and Oracle use `strip_path: false` (services expect `/athena/...`, `/oracle/...`). AgencyHeight uses `strip_path: true` because the `/agencyheight` prefix is a Kong-only routing convention — the Spring Boot app expects `/api/v1/...`
- **AgencyHeight public routes use a separate service** — Do NOT add public sub-routes to `agencyheight-service` with `strip_path: true` and longer paths — this strips the entire path, not just `/agencyheight`. Use `agencyheight-public-service` with `pre-function` instead.
- **`preserve_host: false`** — Let Kong set the upstream Host header (required for ALB-based upstreams)
- **Don't hardcode upstream IPs** — Use DNS names (ALB DNS or Service Discovery) that resolve dynamically
- **Health routes must live on a separate service** — Do NOT try to disable auth plugins at the route level with `enabled: false`. This does not override service+consumer scoped plugins. Instead, create a `*-health-service` with no auth plugins and attach health routes there.
- **Never set a service `path` with `strip_path: false`** — This prepends the service path to the already-complete request path, causing double-prefixing (e.g., `/oracle/oracle/health/live`). Leave service `path` as null and let the route `paths` + `strip_path` control everything.
- **`request-termination` must be per-service, not global** — A global consumer-scoped `request-termination` blocks ALL unauthenticated requests including health checks. Apply it per authenticated service so health services are unaffected.

### Auth0 / JWT
- **Auth0 issuer mismatch → silent 401** — Kong's `jwt` plugin matches the token's `iss` claim against the registered credential `key`. If your JWT is from `agencyheight-dev.us.auth0.com` but Kong only has a credential for `renegade.us.auth0.com`, validation fails silently (no key found → anonymous → 401). Use `AUTH0_DOMAINS` to register all tenants your services use.
- **Auth0 key rotation** — When Auth0 rotates signing keys, run `./scripts/rotate-jwks.sh <KONG_ADMIN_URL>` to update the JWT credential in Kong. This script fetches the current JWKS, compares the `kid`, and updates if changed. Schedule via EventBridge + Lambda for automation. Kong OSS does NOT auto-fetch JWKS.
- **Don't validate audience at Kong** — Kong's `jwt` plugin can check `claims_to_verify` but each service has a different audience. Let services handle this.
- **Don't remove Auth0 from services** — Even with Kong JWT validation, keep service-level Auth0 middleware as defense in depth. Services need claims for authorization logic anyway.
- **AgencyHeight has rich RBAC** — `@PreAuthorize("hasRole('AGENCY_OWNER')")`, tenant context extraction (`agency_id`, `agent_id`, `subscription_tier`). This MUST stay in the service. Kong only validates signature + expiry.

### Operations
- **Test migrations in staging first** — Never run untested migrations in production
- **Monitor RDS connection count** — Kong opens `pg_pool_size` connections per gateway task (10 x N tasks)
- **Don't run `kong migrations bootstrap` twice** — It's idempotent but use `up` for subsequent runs
- **Set `KONG_PG_TIMEOUT`** — Default is 60s which is too long for health checks; use 5000ms

### Migration
- **Don't cut over 100% at once** — Use weighted DNS and validate at each step
- **Keep old ALB rules for 48 hours** — You need a fast rollback path
- **Update all consumers** — Every service calling through Kong needs the `X-API-Key` header
- **Watch for path conflicts** — If services have overlapping paths, Kong route priority matters (longest match wins)

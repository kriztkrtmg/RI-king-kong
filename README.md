# Kong API Gateway — ECS Fargate Deployment

Kong API Gateway (DB mode) for the Renegade Insurance microservices platform. Deployed on AWS ECS Fargate with RDS PostgreSQL.

## Architecture Overview

```
Client Request
     │
     ▼
Route53 (staging.api-gw.joinhobnob.com)
     │
     ▼
Kong Proxy ALB (internet-facing, HTTPS :443)
     │
     ▼
Kong Gateway (ECS Fargate, kong:3.9)
  ├── Plugins: key-auth, jwt, rate-limiting, cors, pre-function
  ├── Auth: API key OR Auth0 JWT signature validation
  └── Routing by path prefix
     │
     ├── /athena/*         → hn-alb → Athena (port 8099)
     ├── /oracle/*         → hn-alb → Oracle (port 8098)
     └── /agencyheight/*   → hn-alb → AgencyHeight (port 8080)
                                       (strips /agencyheight prefix)
```

Kong sits in front of the existing shared ALB (`hn-alb`). Each service keeps its own Auth0 middleware for audience/scope/claims validation. Kong handles authentication (signature + expiry) while services handle authorization.

## Registered Services

Each upstream has two Kong services: one **authenticated** (with key-auth + jwt + request-termination) and one **unauthenticated** (for health checks and public routes). Both point to the same upstream host/port. See [Why separate health services?](#why-separate-health-services) for the rationale.

### Authenticated Services

| Kong Service | Route Path | Upstream Port | Rate Limit | strip_path | Auth |
|--------------|-----------|---------------|------------|------------|------|
| `athena-service` | `/athena` | 8099 | 300/min | false | key-auth + jwt |
| `oracle-service` | `/oracle` | 8098 | 60/min | false | key-auth + jwt |
| `agencyheight-service` | `/agencyheight` | 8080 | 1000/min | true | key-auth + jwt |

### Unauthenticated Services (health + public routes)

| Kong Service | Route Paths | Upstream Port | Auth |
|--------------|------------|---------------|------|
| `athena-health-service` | `/athena/health` | 8099 | none |
| `oracle-health-service` | `/oracle/health` | 8098 | none |
| `agencyheight-public-service` | `/agencyheight/actuator`, `/agencyheight/api/v1/auth`, `/agencyheight/api/v1/billing/plans`, `/agencyheight/api/v1/stripe/webhook`, `/agencyheight/public` | 8080 | none |

Kong routes requests by **longest prefix match**, so `/oracle/health/live` matches `oracle-health-service` (path `/oracle/health`) before `oracle-service` (path `/oracle`). Health probes bypass auth entirely.

### Why Separate Health Services?

The `request-termination` plugin is scoped to the **anonymous consumer + service**. This is what blocks unauthenticated requests with 401:

```
Request → key-auth (no key) → anonymous → jwt (no token) → still anonymous
→ request-termination on anonymous consumer → 401
```

A route-level `enabled: false` override **does not work** for consumer+service scoped plugins — Kong treats them as separate plugin instances. The only clean way to exempt health routes from auth is to place them on a service that has **no auth plugins at all**.

This pattern applies to all services, not just AgencyHeight. Every upstream that needs an unauthenticated health endpoint gets a corresponding `*-health-service`.

### AgencyHeight Routing

AgencyHeight uses a `/agencyheight` prefix with `strip_path: true`. The prefix is a Kong-only convention — the Spring Boot app expects `/api/v1/...`.

- **`agencyheight-service`** — Authenticated routes. `strip_path: true` on path `/agencyheight` strips the prefix before forwarding. Example: `/agencyheight/api/v1/crm/accounts` → upstream gets `/api/v1/crm/accounts`.

- **`agencyheight-public-service`** — Public routes (health, auth, billing plans, Stripe webhooks). Uses `strip_path: false` with longer paths that match before the main route. A `pre-function` Lua plugin strips the `/agencyheight` prefix before forwarding.

Public routes (no auth required):
- `/agencyheight/actuator/health` — Health check (ALB probes)
- `/agencyheight/api/v1/auth/**` — Registration, verification, password reset
- `/agencyheight/api/v1/billing/plans` — Public plan listing
- `/agencyheight/api/v1/stripe/webhook` — Stripe webhook
- `/agencyheight/public/**` — Public assets

### Service Path Field

All Kong services have `path: null` (no service path). The route's `paths` and `strip_path` control what the upstream receives. Setting a service `path` with `strip_path: false` causes double-prefixing (e.g., `/oracle/oracle/health/live`).

## Auth Strategy (Layered)

```
Request arrives at Kong
  │
  ├─ X-API-Key header? → key-auth validates → forward to upstream
  │                         (internal services, SaaS partners)
  │
  ├─ Authorization: Bearer <jwt>? → jwt validates signature + expiry
  │                                   → forward (service re-validates audience/scopes/claims)
  │
  └─ No credentials → request-termination → 401 Unauthorized
```

| Caller Type | Kong Auth | Service Auth |
|-------------|-----------|-------------|
| Internal microservice | API key (key-auth) | Skipped (trusted) |
| End user (browser/mobile) | JWT signature + expiry | Auth0 middleware: audience + scopes + claims |
| SaaS partner (EZLynx) | API key (key-auth) | Skipped (trusted) |
| ALB health check | None (routed to `*-health-service` with no auth plugins) | None |

Each service keeps its own Auth0 middleware because:
- Each service has a different `AUTH0_AUDIENCE`
- Services extract domain-specific claims (AgencyHeight: agency_id, roles, subscription_tier)
- Method-level authorization (`@PreAuthorize`) requires the full JWT in-process

### Multi-Tenant Auth0 Support

Services can use **different Auth0 tenants** (e.g., `agencyheight-dev.us.auth0.com` for local dev, `renegade.us.auth0.com` for staging/production). Kong supports this by registering a JWT credential per tenant on the same consumer.

Kong's `jwt` plugin matches the token's `iss` claim against each credential's `key` field to find the right public key. Tokens from any registered tenant will pass signature validation.

```bash
# Single tenant (staging/production)
AUTH0_DOMAIN=renegade.us.auth0.com \
  ./config/setup-services.sh http://localhost:8001

# Multiple tenants (comma-separated)
AUTH0_DOMAINS=renegade.us.auth0.com,agencyheight-dev.us.auth0.com \
  ./config/setup-services.sh http://localhost:8001
```

| Variable | Purpose |
|----------|---------|
| `AUTH0_DOMAIN` | Single Auth0 tenant (default: `renegade.us.auth0.com`) |
| `AUTH0_DOMAINS` | Comma-separated list of tenants. Overrides `AUTH0_DOMAIN` if set. |

### Auth0 JWKS Key Rotation

Kong OSS stores Auth0's public key statically. When Auth0 rotates signing keys, run:

```bash
./scripts/rotate-jwks.sh https://staging.kong-admin.joinhobnob.com
```

This fetches the current JWKS, compares the `kid` with Kong's stored credential, and updates if changed. Schedule via EventBridge + Lambda for automation.

## Quick Start (Local Development)

```bash
# 1. Start PostgreSQL
cd kong/docker
docker compose up -d postgres

# 2. Run Kong migrations
docker compose run --rm kong-migrations

# 3. Start Kong gateway
docker compose up -d kong

# 4. Register all services
# (Assumes services are running on host machine)
# Set AUTH0_DOMAIN to match the tenant your JWTs are issued from
AUTH0_DOMAIN=agencyheight-dev.us.auth0.com \
ATHENA_HOST=host.docker.internal ATHENA_PORT=8099 \
ORACLE_HOST=host.docker.internal ORACLE_PORT=8098 \
AGENCYHEIGHT_HOST=host.docker.internal AGENCYHEIGHT_PORT=8080 \
  ../config/setup-services.sh http://localhost:8001

# 5. Verify
curl http://localhost:8001/status | jq .
curl http://localhost:8001/services | jq '.data[].name'
curl http://localhost:8000/agencyheight/actuator/health
```

**Endpoints:**
- Proxy: `http://localhost:8000`
- Admin API: `http://localhost:8001`
- Admin GUI: `http://localhost:8002`
- Status: `http://localhost:8100`

## AWS Deployment

### Prerequisites
- Existing ECS cluster and VPC
- ACM wildcard certificate for `*.joinhobnob.com` (covers all Kong subdomains across environments)
- Route53 hosted zone for `joinhobnob.com`
- Terraform >= 1.5
- AWS CLI with [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) (`brew install --cask session-manager-plugin`)
- AWS profile with static IAM access keys (SSO session tokens expire too quickly for long Terraform operations like RDS creation)

### ACM Certificate

If no wildcard cert exists for `*.joinhobnob.com`, request one:

```bash
aws acm request-certificate \
  --domain-name "*.joinhobnob.com" \
  --validation-method DNS \
  --region us-east-1

# Add the DNS validation CNAME to Route53, then wait for ISSUED status
```

### AWS Credentials

Use a named profile with static IAM access keys to avoid session expiry during long-running Terraform operations (RDS creation takes ~8 minutes):

```bash
aws configure set aws_access_key_id <KEY> --profile sujal
aws configure set aws_secret_access_key <SECRET> --profile sujal
aws configure set region us-east-1 --profile sujal
export AWS_PROFILE=sujal
```

### Deploy (Dev)

```bash
cd terraform/environments/dev
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with real values (VPC, subnets, ECS cluster, ACM cert ARN)

terraform init
terraform plan -out=plan.tfplan
terraform apply plan.tfplan

# Force deploy the latest task definition (needed if ECS service was created before task def updates)
aws ecs update-service --cluster dev-api-hn --service kong-dev-gateway-service \
  --task-definition kong-dev-gateway --force-new-deployment
aws ecs wait services-stable --cluster dev-api-hn --services kong-dev-gateway-service

# Run migrations (first time: bootstrap)
# First deployment requires SUBNETS and SECURITY_GROUP since no gateway service is running yet
SUBNETS="<private-subnet-1>,<private-subnet-2>" \
SECURITY_GROUP="$(terraform output -raw kong_gateway_sg_id)" \
  ../../scripts/run-migrations.sh dev

# Subsequent migrations (e.g. Kong version upgrades) pull network config from the running service
# ../../scripts/run-migrations.sh dev up
```

### Configure Services via Admin API

The Admin ALB is **internal** (VPC only). To run the setup script from your local machine, use SSM port forwarding:

```bash
# 1. Get the running Kong task's SSM target
TASK_ARN=$(aws ecs list-tasks --cluster <cluster> --service-name kong-<env>-gateway-service \
  --query 'taskArns[0]' --output text)
TASK_ID=$(echo "$TASK_ARN" | awk -F/ '{print $NF}')
RUNTIME_ID=$(aws ecs describe-tasks --cluster <cluster> --tasks "$TASK_ARN" \
  --query 'tasks[0].containers[?name==`kong-gateway`].runtimeId' --output text)

# 2. Start port forwarding (run in a separate terminal)
aws ssm start-session \
  --target "ecs:<cluster>_${TASK_ID}_${RUNTIME_ID}" \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["8001"],"localPortNumber":["9001"]}'

# 3. Configure services (in your main terminal)
HN_ALB_DNS=$(aws elbv2 describe-load-balancers --names hn-alb-<env> \
  --query 'LoadBalancers[0].DNSName' --output text)
UPSTREAM_ALB_HOST="${HN_ALB_DNS}" \
  config/setup-services.sh http://localhost:9001

# 4. Generate API keys for consumers
curl -X POST http://localhost:9001/consumers/internal-services/key-auth
curl -X POST http://localhost:9001/consumers/saas-integrations/key-auth
```

### Deploy (Staging / Production)

Same steps as dev with environment-specific values. For production, ensure:
- Multi-AZ RDS, 2+ desired tasks, on-demand Fargate
- Use `hn-alb-staging` or `hn-alb-prod` for `HN_ALB_DNS`

### One-Time Setup: Allow Kong → hn-alb

After the first Terraform apply, add an inbound rule on the existing ALB's security group to allow traffic from Kong:

```bash
KONG_GW_SG=$(terraform output -raw kong_gateway_sg_id)
HN_ALB_SG=$(aws elbv2 describe-load-balancers --names hn-alb-<env> \
  --query 'LoadBalancers[0].SecurityGroups[0]' --output text)

aws ec2 authorize-security-group-ingress \
  --group-id "${HN_ALB_SG}" \
  --protocol tcp --port 443 \
  --source-group "${KONG_GW_SG}" \
  --description "Allow HTTPS from Kong gateway"
```

## Directory Structure

```
kong/
├── terraform/
│   ├── modules/
│   │   ├── rds/               # PostgreSQL for Kong config store
│   │   ├── kong-ecs/          # Gateway + migrations task definitions
│   │   ├── kong-alb/          # Proxy ALB (public) + Admin ALB (internal)
│   │   ├── security-groups/   # All Kong security groups
│   │   └── route53/           # DNS records
│   └── environments/
│       ├── dev/               # Minimal resources, debug logging
│       ├── staging/           # Pre-production
│       └── production/        # HA: Multi-AZ RDS, 2+ tasks
├── docker/
│   └── docker-compose.yml     # Local development stack
├── config/
│   └── setup-services.sh      # Register services, routes, plugins via Admin API
├── scripts/
│   ├── run-migrations.sh      # Run Kong DB migrations as ECS task
│   ├── rotate-jwks.sh         # Update Kong JWT credential from Auth0 JWKS
│   └── migrate-existing-services.sh  # Phase 2 DNS migration helper
└── docs/
    ├── architecture.md        # Full architecture & implementation guide
    └── load-balancing-approaches.md  # ALB vs Cloud Map deep-dive
```

## Environment Configuration

| Setting | Dev | Staging | Production |
|---------|-----|---------|------------|
| Kong version | 3.9 | 3.9 | 3.9 |
| ECS CPU/Memory | 256/512 | 512/1024 | 1024/2048 |
| Desired count | 1 | 1 | 2 |
| Autoscale range | 1-1 | 1-3 | 2-8 |
| RDS instance | db.t4g.micro | db.t4g.micro | db.t4g.small |
| RDS Multi-AZ | No | No | Yes |
| Log retention | 7 days | 14 days | 90 days |
| ECS Exec | Enabled | Enabled | Disabled |
| Kong log level | debug | info | notice |
| Proxy ALB | Internet-facing | Internet-facing | Internet-facing |
| Admin ALB | Internal | Internal | Internal |

## Kong Plugins

### Global Plugins
| Plugin | Purpose |
|--------|---------|
| `rate-limiting` | 120/min, 5000/hr default safety net |
| `request-size-limiting` | 10 MB max payload |
| `correlation-id` | X-Request-ID for distributed tracing |
| `file-log` | stdout logging → CloudWatch via awslogs |
| `response-transformer` | Strips `X-Powered-By` and `Server` headers |
| `request-termination` | 401 for anonymous (unauthenticated) requests |

### Per-Service Plugins
| Service | Plugin | Config |
|---------|--------|--------|
| Athena | `rate-limiting` | 300/min, 10000/hr |
| Oracle | `rate-limiting` | 60/min, 2000/hr |
| AgencyHeight | `rate-limiting` | 1000/min, 30000/hr |
| AgencyHeight | `cors` | Origins: agencyheight.com, forms.agencyheight.com, localhost:3000 |
| AgencyHeight | `key-auth` + `jwt` | Layered auth with anonymous fallthrough |
| AgencyHeight (public) | `rate-limiting` | 100/min, 2000/hr |
| AgencyHeight (public) | `pre-function` | Lua: strips `/agencyheight` prefix from path |

## Verification

After deployment, test all auth flows:

```bash
KONG_PROXY="https://staging.api-gw.joinhobnob.com"

# Health checks (no auth)
curl -s "${KONG_PROXY}/athena/health/ready"
curl -s "${KONG_PROXY}/oracle/health/live"
curl -s "${KONG_PROXY}/agencyheight/actuator/health"

# Public AgencyHeight routes (no auth)
curl -s "${KONG_PROXY}/agencyheight/api/v1/billing/plans"

# API key auth (internal services)
curl -s -H "X-API-Key: <key>" "${KONG_PROXY}/athena/v1/enrich"

# JWT auth (end users)
curl -s -H "Authorization: Bearer <token>" \
  "${KONG_PROXY}/agencyheight/api/v1/crm/accounts"

# No credentials → 401
curl -s "${KONG_PROXY}/agencyheight/api/v1/crm/accounts"
```

## Related Repositories

| Repo | Purpose | Deployment |
|------|---------|------------|
| [agencyheight-platform](../../../AgencyHeight/agencyheight-platform) | Java/Spring Boot API | ECS Fargate via `terraform/services/agencyheight/` |
| [oracle](../../../AgencyHeight/oracle) | Go NPN enrichment API | ECS Fargate via `terraform/services/oracle/` |
| [terraform](../../../terraform) | Shared Terraform modules + service deployments | S3 backend per service per env |

## Documentation

**[docs/architecture.md](docs/architecture.md)** — Full architecture & implementation guide:
- Architecture diagrams (Phase 1 and Phase 2)
- Step-by-step deployment instructions
- Phase 2 migration plan with weighted DNS cutover
- Security architecture (network, layered auth, rate limiting)
- Observability (logging, metrics, CloudWatch queries)
- SaaS integration patterns
- Disaster recovery and rollback procedures
- Pitfalls to avoid

**[docs/load-balancing-approaches.md](docs/load-balancing-approaches.md)** — Load balancing deep-dive:
- Current (hn-alb only) vs Transitional (Kong → hn-alb) vs Recommended (Kong upstreams + Cloud Map)
- Kong upstream configuration with active/passive health checks
- AWS Cloud Map setup for ECS service discovery
- Cost and latency comparison

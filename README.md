# Kong API Gateway — ECS Fargate Deployment

Kong API Gateway (DB mode, `kong:3.9`) for the Renegade Insurance microservices platform. Deployed on AWS ECS Fargate with RDS PostgreSQL. Sits in front of the existing shared ALB (`hn-alb`) and routes to upstream services by path prefix.

For deep architecture, deployment walkthroughs, and migration plans, see **[docs/architecture.md](docs/architecture.md)** and **[docs/load-balancing-approaches.md](docs/load-balancing-approaches.md)**.

## Architecture Overview

```
Client → Route53 → Kong Proxy ALB (HTTPS :443) → Kong Gateway (ECS Fargate, kong:3.9)
   │                                                │
   │                                                ├── /athena/*        → hn-alb → Athena       (8099)
   │                                                ├── /oracle/*        → hn-alb → Oracle       (8098)
   │                                                ├── /agencyheight/*  → hn-alb → AgencyHeight (8080) [strips prefix]
   │                                                └── Host: s.aght.us / d.aght.us (short URL host routes)
   │
   └── Plugins: key-auth, jwt, rate-limiting, cors, pre-function, request-termination
```

Kong handles authentication (API key OR Auth0 JWT signature + expiry). Each upstream service keeps its own Auth0 middleware for audience/scope/claims authorization.

## Registered Services

Each upstream has **two** Kong services: one **authenticated** (key-auth + jwt + request-termination) and one **unauthenticated** (health checks, public routes). Both point to the same upstream host/port. See [Why separate health services?](#why-separate-health-services).

### Authenticated Services

| Kong Service | Route Path | Upstream Port | Rate Limit | strip_path | Auth |
|---|---|---|---|---|---|
| `athena-service` | `/athena` | 8099 | 300/min | false | key-auth + jwt |
| `oracle-service` | `/oracle` | 8098 | 60/min | false | key-auth + jwt |
| `agencyheight-service` | `/agencyheight` | 8080 | 1000/min | true | key-auth + jwt |

### Unauthenticated Services (health + public routes)

| Kong Service | Route Paths | Upstream Port |
|---|---|---|
| `athena-health-service` | `/athena/health` | 8099 |
| `oracle-health-service` | `/oracle/health` | 8098 |
| `agencyheight-public-service` | `/agencyheight/actuator`, `/agencyheight/api/v1/auth`, `/agencyheight/api/v1/billing/plans`, `/agencyheight/api/v1/stripe/webhook`, `/agencyheight/public` | 8080 |
| `agencyheight-short-url` | host: `s.aght.us` (staging) / `d.aght.us` (dev) | 8080 |

Kong routes by **longest prefix match**, so `/oracle/health/live` matches `oracle-health-service` before `oracle-service`. Health probes bypass auth entirely.

### Why Separate Health Services?

The `request-termination` plugin is scoped to the **anonymous consumer + service**. A route-level `enabled: false` override does not work for consumer+service scoped plugins. The only clean way to exempt health routes from auth is to put them on a service that has no auth plugins at all. This pattern applies to all upstreams.

### AgencyHeight Path Handling

`agencyheight-service` uses `strip_path: true` on `/agencyheight` (Kong-only convention; the Spring Boot app expects `/api/v1/...`). `agencyheight-public-service` uses `strip_path: false` with longer paths and a `pre-function` Lua plugin that strips the prefix.

All Kong services have `path: null` — routing is controlled by the route's `paths` and `strip_path`. Setting a service `path` causes double-prefixing.

## Auth Strategy (Layered)

| Caller | Kong Auth | Service Auth |
|---|---|---|
| Internal microservice | API key (`X-API-Key`) | Skipped (trusted) |
| End user (browser/mobile) | JWT signature + expiry | Auth0 middleware: audience + scopes + claims |
| SaaS partner (e.g., EZLynx) | API key | Skipped (trusted) |
| ALB health check | None (separate health service) | None |

No credentials → `request-termination` → 401.

### Multi-Tenant Auth0

Services can use different Auth0 tenants (e.g., `agencyheight-dev.us.auth0.com` for dev, `renegade.us.auth0.com` for staging/prod). Kong's `jwt` plugin matches the token's `iss` claim against each registered credential's `key`. Pass `AUTH0_DOMAINS=tenant1,tenant2,...` (comma-separated) to `setup-services.sh` to register multiple tenants on the same consumer; `AUTH0_DOMAIN` (singular) is the single-tenant fallback.

### Auth0 JWKS Key Rotation

Kong OSS stores the Auth0 public key statically. On rotation:

```bash
./scripts/rotate-jwks.sh https://staging.kong-admin.joinhobnob.com
```

The script fetches current JWKS, compares `kid` against Kong's stored credential, and updates if changed. The `Configure Kong` GitHub Actions workflow runs `rotate-jwks.sh` for each `AUTH0_DOMAINS` entry on every dispatch.

## Quick Start (Local Development)

```bash
cd docker
docker compose up -d postgres
docker compose run --rm kong-migrations
docker compose up -d kong

# Register services (assumes upstream services are running on the host)
AUTH0_DOMAIN=agencyheight-dev.us.auth0.com \
ATHENA_HOST=host.docker.internal ATHENA_PORT=8099 \
ORACLE_HOST=host.docker.internal ORACLE_PORT=8098 \
AGENCYHEIGHT_HOST=host.docker.internal AGENCYHEIGHT_PORT=8080 \
  ../config/setup-services.sh http://localhost:8001
```

Local endpoints: Proxy `:8000` · Admin API `:8001` · Admin GUI `:8002` · Status `:8100`.

## AWS Deployment

### Prerequisites
- Existing ECS cluster and VPC
- ACM wildcard cert for `*.joinhobnob.com`
- Route53 hosted zone for `joinhobnob.com`
- Terraform >= 1.5
- AWS CLI with [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
- AWS profile with static IAM access keys (SSO session tokens expire during long Terraform runs like RDS creation)

### Terraform layout

Two layouts coexist in this repo (a known TBD — see Open Questions):

- **`infra/terraform/`** — current split-config layout (used by `terraform init -backend-config=environments/<env>.tfbackend` + `-var-file=environments/<env>.tfvars`). Backend is shared; per-env values live in `environments/*.tfvars{,.example}` and `environments/*.tfbackend`. Examples exist for `staging` and `production`.
- **`terraform/environments/{dev,staging,production}/main.tf`** — older self-contained per-env configs. `scripts/run-migrations.sh` reads `terraform output` from this layout.

Both reference the modules under `terraform/modules/` (`rds`, `kong-ecs`, `kong-alb`, `security-groups`, `route53`).

### Deploy (split layout — preferred)

```bash
cd infra/terraform
terraform init -backend-config=environments/staging.tfbackend
terraform plan  -var-file=environments/staging.tfvars -out=plan.tfplan
terraform apply plan.tfplan
```

### Run migrations (AWS)

```bash
./scripts/run-migrations.sh <dev|staging|production> [bootstrap|up]
```

Use `bootstrap` for the first deploy, `up` for subsequent Kong version upgrades. First-time runs must provide `SUBNETS` and `SECURITY_GROUP` env vars (no running gateway service to read network config from).

### Configure Kong via Admin API

The Admin ALB is **internal** (VPC only). Two options:

**GitHub Actions** — `.github/workflows/configure.yml` (`workflow_dispatch`) uploads scripts to S3, runs a one-shot ECS Fargate task to call `setup-services.sh` and `rotate-jwks.sh` against the internal admin ALB, then cleans up. Pick `dev | staging | production` as input.

**Local via SSM port forwarding** — see [docs/architecture.md](docs/architecture.md) for the full step-by-step (lists tasks, starts an `AWS-StartPortForwardingSession`, runs `setup-services.sh` against `http://localhost:9001`).

### One-time: allow Kong → hn-alb

After the first apply, add an inbound rule on the existing `hn-alb` security group permitting traffic from the Kong gateway SG on port 443. See [docs/architecture.md](docs/architecture.md).

## Kong Manager GUI (optional)

Set `enable_admin_gui = true` plus `admin_gui_domain`, `admin_gui_api_domain`, `admin_gui_allowed_cidrs`, and `agencyheight_acm_certificate_arn` in the `*.tfvars`. The GUI is exposed via the proxy ALB on a separate listener with IP allow-listing. Disabled by default.

## Directory Structure

```
king-kong/
├── infra/terraform/             # Split-config Terraform (backend.tf, service.tf, variables.tf, ...)
│   └── environments/            # *.tfvars + *.tfbackend per env (staging, production examples)
├── terraform/
│   ├── modules/                 # rds, kong-ecs, kong-alb, security-groups, route53
│   └── environments/            # Older self-contained per-env configs (dev, staging, production)
├── docker/docker-compose.yml    # Local dev stack (Postgres 16 + Kong 3.9)
├── config/setup-services.sh     # Idempotent Kong Admin API client
├── scripts/
│   ├── run-migrations.sh        # Run Kong DB migrations as ECS task
│   ├── rotate-jwks.sh           # Update Kong JWT credential from Auth0 JWKS
│   └── migrate-existing-services.sh  # Phase 2 DNS migration helper
├── .github/workflows/configure.yml   # Manual workflow to (re)configure Kong per env
└── docs/
    ├── architecture.md
    └── load-balancing-approaches.md
```

## Environment Configuration

| Setting | Dev | Staging | Production |
|---|---|---|---|
| Kong version | 3.9 | 3.9 | 3.9 |
| ECS CPU/Memory | 256/512 | 512/1024 | 1024/2048 |
| Desired count | 1 | 1 | 2 |
| Autoscale | 1-1 | 1-3 | 2-8 |
| RDS instance | db.t4g.micro | db.t4g.micro | db.t4g.small |
| RDS Multi-AZ | No | No | Yes |
| Log retention | 7d | 14d | 90d |
| Kong log level | debug | info | notice |
| Proxy ALB | Internet-facing | Internet-facing | Internet-facing |
| Admin ALB | Internal | Internal | Internal |

## Verification

```bash
KONG_PROXY="https://staging.api-gw.joinhobnob.com"
curl -s "${KONG_PROXY}/agencyheight/actuator/health"                        # 200, no auth
curl -s "${KONG_PROXY}/agencyheight/api/v1/billing/plans"                   # 200, public
curl -s -H "X-API-Key: <key>" "${KONG_PROXY}/athena/v1/enrich"              # API key
curl -s -H "Authorization: Bearer <jwt>" "${KONG_PROXY}/agencyheight/api/v1/crm/accounts"
curl -s "${KONG_PROXY}/agencyheight/api/v1/crm/accounts"                    # → 401
```

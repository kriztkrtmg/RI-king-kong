# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Kong API Gateway (v3.9, DB mode) for the Renegade Insurance microservices platform. Deployed on AWS ECS Fargate with RDS PostgreSQL. Kong sits in front of the existing shared ALB (`hn-alb`) and routes to three upstream services: Athena (Go, port 8099), Oracle (Go, port 8098), and AgencyHeight (Spring Boot, port 8080).

## Common Commands

### Local Development
```bash
cd docker
docker compose up -d postgres
docker compose run --rm kong-migrations
docker compose up -d kong
```
Local endpoints: Proxy `:8000`, Admin API `:8001`, Admin GUI `:8002`, Status `:8100`

### Configure Services (Local)
```bash
AUTH0_DOMAIN=agencyheight-dev.us.auth0.com \
ATHENA_HOST=host.docker.internal ATHENA_PORT=8099 \
ORACLE_HOST=host.docker.internal ORACLE_PORT=8098 \
AGENCYHEIGHT_HOST=host.docker.internal AGENCYHEIGHT_PORT=8080 \
  ./config/setup-services.sh http://localhost:8001
```

### Configure Services (AWS — targets existing ALB)
```bash
HN_ALB_DNS=$(aws elbv2 describe-load-balancers --names hn-alb-staging \
  --query 'LoadBalancers[0].DNSName' --output text)
UPSTREAM_ALB_HOST="${HN_ALB_DNS}" \
  ./config/setup-services.sh https://staging.kong-admin.joinhobnob.com
```

### Terraform
```bash
cd infra/terraform
terraform init -backend-config=environments/{dev|staging|production}.tfbackend
terraform plan -var-file=environments/{dev|staging|production}.tfvars -out=plan.tfplan
terraform apply plan.tfplan
```

### Run Migrations (AWS)
```bash
./scripts/run-migrations.sh <dev|staging|production> [bootstrap|up]
```
Use `bootstrap` for first deploy, `up` for subsequent Kong version upgrades.

### Rotate Auth0 JWKS
```bash
./scripts/rotate-jwks.sh <KONG_ADMIN_URL>
```

## Architecture

### Request Flow
```
Client → Route53 → Kong Proxy ALB (HTTPS :443) → Kong Gateway (ECS Fargate)
  → Routes by path prefix → hn-alb (existing ALB) → Upstream service
```

### Layered Authentication
Kong validates credentials (API key OR JWT signature+expiry). Upstream services handle authorization (audience, scopes, claims). Unauthenticated requests hit `request-termination` → 401.

- **API key** (`X-API-Key`): internal microservices, SaaS partners (EZLynx)
- **JWT** (`Authorization: Bearer`): end users via Auth0
- **No auth**: health/public routes on separate `*-health-service` Kong services

### Health Check Pattern
Each upstream has **two** Kong services: one authenticated, one unauthenticated (for health/public routes). This is required because `request-termination` is scoped to consumer+service and route-level overrides don't work. Health routes use longest-prefix-match to route before authenticated routes.

### AgencyHeight Path Handling
AgencyHeight uses `/agencyheight` prefix (Kong-only convention). The authenticated service uses `strip_path: true`. Public routes on `agencyheight-public-service` use a `pre-function` Lua plugin to strip the prefix. The Spring Boot app expects paths without the `/agencyheight` prefix.

### Upstream Targeting Modes
- **Phase 1 (current):** `UPSTREAM_ALB_HOST` — Kong targets the existing shared ALB on HTTPS :443
- **Phase 2 (future):** Individual `*_HOST`/`*_PORT` vars — Kong targets services directly via Cloud Map

## Key Files

- `config/setup-services.sh` — Idempotent Kong Admin API client (registers all services, routes, plugins, consumers). Uses PUT for create-or-update semantics.
- `docker/docker-compose.yml` — Local dev stack (PostgreSQL 16 + Kong 3.9)
- `scripts/run-migrations.sh` — Runs Kong DB migrations as one-shot ECS Fargate task
- `scripts/rotate-jwks.sh` — Detects Auth0 key rotation and updates Kong JWT credential
- `scripts/migrate-existing-services.sh` — Phase 2 helper for weighted DNS cutover

## Terraform Structure

Root config: `infra/terraform/` — split by concern (`versions.tf`, `backend.tf`, `provider.tf`, `variables.tf`, `data.tf`, `service.tf`, `outputs.tf`). Environment-specific values in `infra/terraform/environments/{env}.tfvars`.

Modules in `terraform/modules/`:
- **rds/** — PostgreSQL 16.4, credentials auto-generated and stored in Secrets Manager
- **kong-ecs/** — ECS task definitions (gateway + migrations), IAM roles, CloudWatch logs, autoscaling
- **kong-alb/** — Proxy ALB (internet-facing) + Admin ALB (internal), HTTPS listeners with ACM
- **security-groups/** — Kong ALB, Admin ALB, and Gateway security groups
- **route53/** — DNS alias records for proxy and admin domains

## Conventions

- All shell scripts use `set -euo pipefail`
- `setup-services.sh` is idempotent — safe to re-run at any time
- Multi-tenant Auth0: set `AUTH0_DOMAINS` (comma-separated) to register JWT credentials for multiple tenants
- Kong service `path` is always `null` — routing is controlled entirely by route `paths` and `strip_path`
- RDS passwords are auto-generated and stored in AWS Secrets Manager (never hardcoded)
- Global rate limit (120/min) is a safety net; per-service limits are the primary control
- Oracle has the tightest rate limit (60/min) because NIPR lookups cost money

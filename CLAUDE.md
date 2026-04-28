# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Kong API Gateway (v3.9, DB mode) for the Renegade Insurance microservices platform. Deployed on AWS ECS Fargate with RDS PostgreSQL. Kong sits in front of the existing shared ALB (`hn-alb`) and routes to upstreams: **Athena** (Go, port 8099), **Oracle** (Go, port 8098), **AgencyHeight** (Spring Boot, port 8080).

The repo is Lua plugin config + Bash + Terraform + Docker — there is no application code to compile here. The runtime is the official `kong:3.9` image; everything in this repo provisions, configures, or operates that image.

## Renegade Engineering Vault

Shared engineering knowledge lives at `~/vaults/renegade` (Obsidian + Git). Read it before architectural changes, incident response, or unfamiliar onboarding.

- Service notes: `~/vaults/renegade/services/`
- ADRs: `~/vaults/renegade/adrs/`
- Runbooks: `~/vaults/renegade/runbooks/`
- Incidents: `~/vaults/renegade/incidents/`

This service's vault note: `~/vaults/renegade/services/king-kong.md` — create if missing. New architectural decisions (auth strategy, upstream routing modes, Phase 2 cutover) go in `~/vaults/renegade/adrs/` before implementation.

## Common Commands

### Local development
```bash
cd docker
docker compose up -d postgres
docker compose run --rm kong-migrations
docker compose up -d kong
```
Local endpoints: Proxy `:8000`, Admin API `:8001`, Admin GUI `:8002`, Status `:8100`.

### Configure services (local)
```bash
AUTH0_DOMAIN=agencyheight-dev.us.auth0.com \
ATHENA_HOST=host.docker.internal ATHENA_PORT=8099 \
ORACLE_HOST=host.docker.internal ORACLE_PORT=8098 \
AGENCYHEIGHT_HOST=host.docker.internal AGENCYHEIGHT_PORT=8080 \
  ./config/setup-services.sh http://localhost:8001
```

### Configure services (AWS — targets existing ALB)
```bash
HN_ALB_DNS=$(aws elbv2 describe-load-balancers --names hn-alb-staging \
  --query 'LoadBalancers[0].DNSName' --output text)
UPSTREAM_ALB_HOST="${HN_ALB_DNS}" \
  ./config/setup-services.sh https://staging.kong-admin.joinhobnob.com
```

In CI, `.github/workflows/configure.yml` (`workflow_dispatch`) does the equivalent: uploads scripts to S3, runs a one-shot ECS Fargate task in private subnets, and runs `setup-services.sh` + `rotate-jwks.sh` (per `AUTH0_DOMAINS` entry) against the internal admin ALB.

### Terraform
```bash
cd infra/terraform
terraform init -backend-config=environments/{staging|production}.tfbackend
terraform plan  -var-file=environments/{staging|production}.tfvars -out=plan.tfplan
terraform apply plan.tfplan
```
The older self-contained layout under `terraform/environments/{dev,staging,production}/main.tf` still exists and is what `scripts/run-migrations.sh` reads via `terraform output`. Both reference the same modules under `terraform/modules/`.

### Run migrations (AWS)
```bash
./scripts/run-migrations.sh <dev|staging|production> [bootstrap|up]
```
Use `bootstrap` for first deploy, `up` for subsequent Kong version upgrades.

### Rotate Auth0 JWKS
```bash
./scripts/rotate-jwks.sh <KONG_ADMIN_URL>
```

## Architecture

### Request flow
```
Client → Route53 → Kong Proxy ALB (HTTPS :443) → Kong Gateway (ECS Fargate)
  → Routes by path prefix (or Host for short URLs) → hn-alb → upstream service
```

### Layered authentication
Kong validates credentials (API key OR JWT signature + expiry). Upstream services handle authorization (audience, scopes, claims). Unauthenticated requests hit `request-termination` → 401.

- **API key** (`X-API-Key`): internal microservices, SaaS partners (e.g., EZLynx)
- **JWT** (`Authorization: Bearer`): end users via Auth0 (multi-tenant via `AUTH0_DOMAINS`)
- **No auth**: health/public routes on separate `*-health-service` Kong services

### Health-check pattern
Each upstream has **two** Kong services: one authenticated, one unauthenticated. This is required because `request-termination` is scoped to consumer+service and route-level overrides don't work. Health routes win via longest-prefix match.

### Short-URL host routing
`agencyheight-short-url` is a host-based route on `s.aght.us` (staging) / `d.aght.us` (dev) that forwards to AgencyHeight without path-prefix matching. The host is selected per environment in `.github/workflows/configure.yml` and passed to `setup-services.sh` as `SHORT_URL_HOST`.

### AgencyHeight path handling
`agencyheight-service` uses `strip_path: true` on `/agencyheight` (Kong-only convention; the Spring Boot app expects `/api/v1/...`). `agencyheight-public-service` uses `strip_path: false` plus a `pre-function` Lua plugin that strips the prefix. Service `path` is always `null`; routing is controlled entirely by route `paths` and `strip_path`.

### Upstream targeting modes
- **Phase 1 (current):** `UPSTREAM_ALB_HOST` — Kong targets the existing shared ALB on HTTPS :443.
- **Phase 2 (future):** Individual `*_HOST` / `*_PORT` vars — Kong targets services directly via Cloud Map. See `docs/load-balancing-approaches.md`.

### Kong Manager GUI (optional)
Disabled by default. Enable via `enable_admin_gui = true` plus `admin_gui_domain`, `admin_gui_api_domain`, `admin_gui_allowed_cidrs`, `agencyheight_acm_certificate_arn` in `*.tfvars`. Exposed via the proxy ALB on a separate listener with IP allow-listing.

## Key Files

- `config/setup-services.sh` — Idempotent Kong Admin API client (services, routes, plugins, consumers, JWT credentials per Auth0 domain). Uses PUT for create-or-update.
- `docker/docker-compose.yml` — Local dev stack (Postgres 16 + Kong 3.9). Local-dev-only DB password is hardcoded for convenience.
- `scripts/run-migrations.sh` — Runs Kong DB migrations as a one-shot ECS Fargate task.
- `scripts/rotate-jwks.sh` — Detects Auth0 key rotation and updates the Kong JWT credential. Uses openssl to extract the RSA public key from the JWKS.
- `scripts/migrate-existing-services.sh` — Phase 2 helper for weighted DNS cutover.
- `.github/workflows/configure.yml` — Manual workflow that runs `setup-services.sh` + `rotate-jwks.sh` from inside the VPC via a transient ECS task.

## Terraform Structure

Two coexisting layouts:

- **`infra/terraform/`** — split-config root (`backend.tf`, `provider.tf`, `variables.tf`, `data.tf`, `service.tf`, `outputs.tf`). Per-env values in `infra/terraform/environments/{env}.tfvars` + `{env}.tfbackend`. `staging` and `production` examples checked in; real `*.tfvars` are gitignored.
- **`terraform/environments/{dev,staging,production}/main.tf`** — older self-contained per-env configs.

Modules in `terraform/modules/`:
- **rds/** — PostgreSQL, credentials auto-generated and stored in Secrets Manager
- **kong-ecs/** — ECS task definitions (gateway + migrations), IAM, CloudWatch logs, autoscaling
- **kong-alb/** — Proxy ALB (internet-facing) + Admin ALB (internal), HTTPS listeners with ACM, optional GUI listener
- **security-groups/** — Kong ALB, Admin ALB, Gateway, RDS SGs
- **route53/** — DNS aliases for proxy and admin domains

## Conventions

- All shell scripts use `set -euo pipefail`
- `setup-services.sh` is idempotent — safe to re-run
- Multi-tenant Auth0: set `AUTH0_DOMAINS` (comma-separated) to register a JWT credential per tenant on the same consumer
- Kong service `path` is always `null` — routing is controlled entirely by route `paths` and `strip_path`
- RDS passwords are auto-generated and stored in AWS Secrets Manager (never hardcoded)
- Global rate limit (120/min) is a safety net; per-service limits are the primary control
- Oracle has the tightest rate limit (60/min) because NIPR lookups cost money

## When to update the vault

- New cross-cutting decision (auth strategy change, upstream routing mode, plugin set) → write an ADR
- Production incident touching Kong → postmortem in `~/vaults/renegade/incidents/`
- Architectural change → update `services/king-kong.md`

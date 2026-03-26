# Load Balancing Approaches — Current vs Recommended

## Table of Contents

1. [Kong's Built-in Load Balancing](#kongs-built-in-load-balancing)
2. [Approach Comparison](#approach-comparison)
3. [Current: No Gateway (hn-alb only)](#current-no-gateway)
4. [Transitional: Kong → hn-alb](#transitional-kong--hn-alb)
5. [Recommended: Kong Upstreams + Cloud Map](#recommended-kong-upstreams--cloud-map)
6. [Implementation Guide (Recommended)](#implementation-guide)
7. [Decision Matrix](#decision-matrix)

---

## Kong's Built-in Load Balancing

Kong is a full L7 load balancer, not just a proxy. It natively supports:

| Feature | Description |
|---------|-------------|
| **Upstreams** | Logical grouping of backend instances (like an ALB target group) |
| **Targets** | Individual backend IPs/hosts with weights (like ALB targets) |
| **Health Checks** | Active probing + passive circuit breaking |
| **Algorithms** | Round-robin, consistent-hashing, least-connections, latency |
| **DNS Discovery** | Resolves A/SRV records, refreshes on TTL, auto-discovers new instances |
| **Weighted Routing** | Per-target weights for canary/blue-green deployments |
| **Circuit Breaking** | Automatically removes unhealthy targets, re-adds when healthy |

This means **Kong can replace ALB's load balancing entirely** for services behind the gateway.

---

## Approach Comparison

```
┌─────────────────────────────────────────────────────────────────────────┐
│  CURRENT (no Kong)                                                      │
│                                                                         │
│  Client → hn-alb (HTTPS :443) → target group → ECS task                │
│                                                                         │
│  Load balancing: ALB (round-robin across healthy targets)               │
│  Hops: 1 ALB                                                           │
│  Service discovery: ALB + ECS service integration (automatic)           │
└─────────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────────┐
│  TRANSITIONAL (Kong → hn-alb)                                           │
│                                                                         │
│  Client → Kong ALB → Kong → hn-alb → target group → ECS task           │
│                                                                         │
│  Load balancing: ALB (redundant — Kong just passes to single host)      │
│  Hops: 2 ALBs + 1 Kong                                                 │
│  Service discovery: N/A (Kong targets a single ALB DNS name)            │
│  Problem: Kong's LB features completely unused, extra latency + cost    │
└─────────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────────┐
│  RECOMMENDED (Kong upstreams + Cloud Map)                               │
│                                                                         │
│  Client → Kong ALB → Kong → ECS tasks (direct by IP)                   │
│                                                                         │
│  Load balancing: Kong (round-robin, health checks, circuit breaking)    │
│  Hops: 1 ALB + 1 Kong                                                  │
│  Service discovery: AWS Cloud Map DNS → Kong DNS-based targets          │
│  Benefit: Kong LB fully utilized, hn-alb removed from path             │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## Current: No Gateway

How traffic flows today without Kong:

```
                    Route53
                    staging.api.joinhobnob.com
                           │
                    ┌──────▼──────────────┐
                    │  hn-alb-staging      │
                    │  HTTPS :443          │
                    │                      │
                    │  Listener rules:     │
                    │  /api/v1/* → tg-ah   │
                    │  /athena/* → tg-a    │
                    │  /oracle/* → tg-o    │
                    └──┬───────┬──────┬───┘
                       │       │      │
              ┌────────▼──┐ ┌──▼─────┐ ┌──▼──────────┐
              │ ah-tg     │ │ tg-a   │ │ tg-o        │
              │ 10.0.3.4  │ │10.0.1.5│ │ 10.0.2.8    │
              │ :8080     │ │:8099   │ │ :8098       │
              └───────────┘ └────────┘ └─────────────┘
              AgencyHeight   Athena      Oracle
```

**How it works:**
- ECS service registers task IPs into ALB target groups automatically
- ALB health checks each target and removes unhealthy ones
- ALB distributes requests round-robin across healthy targets

**What it does well:**
- Zero config — ECS + ALB integration is automatic
- Battle-tested AWS-managed load balancing
- Simple mental model

**What it lacks:**
- No centralized auth, rate limiting, or logging
- No per-consumer policies
- Path-based routing gets messy with many services
- No request/response transformation

---

## Transitional: Kong → hn-alb

The approach from the initial setup where Kong proxies through the existing ALB:

```
                    Route53
                    staging.api-gw.joinhobnob.com
                           │
                    ┌──────▼──────────────┐
                    │  Kong Proxy ALB      │
                    │  HTTPS :443          │     ← ALB hop #1
                    └──────┬──────────────┘
                           │
                    ┌──────▼──────────────┐
                    │  Kong Gateway (ECS)  │
                    │  Upstream config:    │
                    │   host: hn-alb-xxx   │     ← Kong treats hn-alb as
                    │   port: 443          │        a single upstream host
                    │   protocol: https    │        (no Kong LB here)
                    └──────┬──────────────┘
                           │
                    ┌──────▼──────────────┐
                    │  hn-alb-staging      │     ← ALB hop #2 (REDUNDANT)
                    │  /api/v1/* → tg-ah   │
                    │  /athena/* → tg-a    │
                    │  /oracle/* → tg-o    │
                    └──┬──────┬───────┬───┘
                       │      │       │
                   ECS tasks (AgencyHeight, Athena, Oracle)
```

**Problems:**
- **Double load balancing** — Kong's ALB balances across Kong tasks, then hn-alb balances across service tasks. Kong's own upstream LB is completely unused.
- **Extra latency** — Every request traverses two ALBs plus Kong (~5-15ms added)
- **Extra cost** — You're paying for hn-alb to process traffic that Kong already routed correctly
- **Redundant health checks** — Both ALBs independently health-check their targets
- **Kong can't circuit-break individual targets** — It only sees hn-alb as one host, so if one ECS task is slow, Kong can't remove it

**When this approach makes sense:**
- **Day 1 migration only** — Get Kong running with zero changes to existing services
- **Validation period** — Prove Kong works before changing upstream topology
- Should be replaced within 1-2 sprints

---

## Recommended: Kong Upstreams + Cloud Map

Kong load-balances directly to ECS task IPs via DNS-based service discovery:

```
                    Route53
                    staging.api-gw.joinhobnob.com
                           │
                    ┌──────▼──────────────┐
                    │  Kong Proxy ALB      │     ← Single ALB (for Kong itself)
                    │  HTTPS :443          │
                    └──────┬──────────────┘
                           │
                    ┌──────▼────────────────────────────────────────┐
                    │  Kong Gateway (ECS)                            │
                    │                                                │
                    │  Upstream: athena-upstream                     │
                    │    Algorithm: round-robin                      │
                    │    Health check: GET /athena/health/ready      │
                    │    Targets: 10.0.1.5:8099, 10.0.1.12:8099     │
                    │                                                │
                    │  Upstream: oracle-upstream                     │
                    │    Algorithm: round-robin                      │
                    │    Health check: GET /oracle/health/live       │
                    │    Targets: 10.0.2.8:8098, 10.0.2.15:8098     │
                    │                                                │
                    │  Upstream: agencyheight-upstream               │
                    │    Algorithm: round-robin                      │
                    │    Health check: GET /actuator/health          │
                    │    Targets: 10.0.3.4:8080, 10.0.3.11:8080     │
                    └────┬──────────────────┬──────────┬───────────┘
                         │                  │          │
            ┌────────────▼───┐  ┌───────────▼──┐  ┌───▼──────────────┐
            │ AgencyHeight   │  │ Athena (ECS) │  │ Oracle (ECS)     │
            │ 10.0.3.4:8080  │  │ 10.0.1.5     │  │ 10.0.2.8:8098   │
            │ 10.0.3.11:8080 │  │ 10.0.1.12    │  │ 10.0.2.15:8098  │
            └────────────────┘  └──────────────┘  └──────────────────┘
                 ▲                   ▲                   ▲
                 │                   │                   │
            AWS Cloud Map       AWS Cloud Map       AWS Cloud Map
            ah.internal         athena.internal     oracle.internal
```

**How it works:**

1. **AWS Cloud Map** creates a private DNS namespace (e.g. `internal.hobnob`)
2. Each ECS service registers its tasks as DNS A records (e.g. `athena.internal.hobnob` → `10.0.1.5, 10.0.1.12`)
3. ECS automatically adds/removes IPs as tasks start/stop
4. **Kong upstream** is configured with `host: athena.internal.hobnob` — Kong resolves the DNS and gets all task IPs
5. Kong distributes requests across those IPs using its built-in load balancing
6. Kong's **active health checks** probe each target independently and removes unhealthy ones
7. Kong's **passive health checks** (circuit breaking) detect failures in real-time and stop sending traffic to bad targets

**What this gives you:**

| Feature | hn-alb approach | Kong upstream + Cloud Map |
|---------|----------------|--------------------------|
| ALB hops | 2 | 1 (Kong's ALB only) |
| Load balancing | ALB (Kong unused) | Kong (full feature set) |
| Health checks | ALB only | Kong active + passive |
| Circuit breaking | None | Kong auto-removes bad targets |
| Latency overhead | ~10-15ms extra | ~2-5ms (direct) |
| Cost | Paying for hn-alb traffic | hn-alb removed from data path |
| Per-target control | None | Weights, slow-start, hash-based routing |
| Canary deploys | ALB weighted TG (limited) | Kong target weights (fine-grained) |
| Observability | ALB metrics only | Kong per-target latency + error metrics |

---

## Implementation Guide

### Step 1: Create Cloud Map Namespace

Add to your shared infrastructure Terraform (or a new module):

```hcl
resource "aws_service_discovery_private_dns_namespace" "internal" {
  name = "internal.hobnob"
  vpc  = var.vpc_id

  tags = {
    Project   = "shared-infrastructure"
    ManagedBy = "terraform"
  }
}
```

### Step 2: Register ECS Services with Cloud Map

Update the Athena ECS service Terraform to register with Cloud Map:

```hcl
resource "aws_service_discovery_service" "athena" {
  name = "athena"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.internal.id

    dns_records {
      ttl  = 10
      type = "A"
    }

    routing_policy = "MULTIVALUE"
  }

  health_check_custom_config {
    failure_threshold = 1
  }
}

resource "aws_ecs_service" "athena" {
  # ... existing config ...

  service_registries {
    registry_arn = aws_service_discovery_service.athena.arn
  }
}
```

Same pattern for Oracle and AgencyHeight:

```hcl
resource "aws_service_discovery_service" "oracle" {
  name = "oracle"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.internal.id

    dns_records {
      ttl  = 10
      type = "A"
    }

    routing_policy = "MULTIVALUE"
  }

  health_check_custom_config {
    failure_threshold = 1
  }
}

resource "aws_service_discovery_service" "agencyheight" {
  name = "agencyheight"

  dns_config {
    namespace_id = aws_service_discovery_private_dns_namespace.internal.id

    dns_records {
      ttl  = 10
      type = "A"
    }

    routing_policy = "MULTIVALUE"
  }

  health_check_custom_config {
    failure_threshold = 1
  }
}
```

### Step 3: Configure Kong Upstreams (replaces simple service config)

```bash
KONG_ADMIN="${KONG_ADMIN:-http://localhost:8001}"

# --- Athena Upstream ---
curl -sf -X PUT "${KONG_ADMIN}/upstreams/athena-upstream" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "athena-upstream",
    "algorithm": "round-robin",
    "hash_on": "none",
    "slots": 10000,
    "healthchecks": {
      "active": {
        "type": "http",
        "http_path": "/athena/health/ready",
        "timeout": 5,
        "concurrency": 5,
        "healthy": {
          "interval": 10,
          "successes": 2,
          "http_statuses": [200]
        },
        "unhealthy": {
          "interval": 5,
          "http_failures": 3,
          "tcp_failures": 3,
          "timeouts": 3,
          "http_statuses": [429, 500, 502, 503, 504]
        }
      },
      "passive": {
        "type": "http",
        "healthy": {
          "successes": 5,
          "http_statuses": [200, 201, 202, 204]
        },
        "unhealthy": {
          "http_failures": 5,
          "tcp_failures": 3,
          "timeouts": 3,
          "http_statuses": [429, 500, 502, 503, 504]
        }
      }
    }
  }'

# --- Oracle Upstream ---
curl -sf -X PUT "${KONG_ADMIN}/upstreams/oracle-upstream" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "oracle-upstream",
    "algorithm": "round-robin",
    "slots": 10000,
    "healthchecks": {
      "active": {
        "type": "http",
        "http_path": "/oracle/health/live",
        "timeout": 5,
        "concurrency": 5,
        "healthy": {
          "interval": 10,
          "successes": 2,
          "http_statuses": [200]
        },
        "unhealthy": {
          "interval": 5,
          "http_failures": 3,
          "tcp_failures": 3,
          "timeouts": 3,
          "http_statuses": [429, 500, 502, 503, 504]
        }
      },
      "passive": {
        "type": "http",
        "healthy": {
          "successes": 5,
          "http_statuses": [200, 201, 202, 204]
        },
        "unhealthy": {
          "http_failures": 5,
          "tcp_failures": 3,
          "timeouts": 3,
          "http_statuses": [429, 500, 502, 503, 504]
        }
      }
    }
  }'
```

### Step 4: Add Targets (DNS-based)

With Cloud Map, you add the DNS name as a target. Kong resolves it and discovers all task IPs:

```bash
# Kong resolves athena.internal.hobnob → [10.0.1.5, 10.0.1.12]
# and load-balances across all returned IPs.
curl -sf -X POST "${KONG_ADMIN}/upstreams/athena-upstream/targets" \
  -d target=athena.internal.hobnob:8099 \
  -d weight=100

curl -sf -X POST "${KONG_ADMIN}/upstreams/oracle-upstream/targets" \
  -d target=oracle.internal.hobnob:8098 \
  -d weight=100

curl -sf -X POST "${KONG_ADMIN}/upstreams/agencyheight-upstream/targets" \
  -d target=agencyheight.internal.hobnob:8080 \
  -d weight=100
```

> Kong re-resolves DNS based on the record's TTL (set to 10s in Cloud Map).
> When ECS adds or removes a task, Cloud Map updates the DNS record,
> and Kong picks up the change within 10 seconds.

### Step 5: Point Services at Upstreams (instead of hn-alb)

```bash
# Update Athena service to use the upstream instead of a direct host
curl -sf -X PATCH "${KONG_ADMIN}/services/athena-service" \
  -H "Content-Type: application/json" \
  -d '{
    "host": "athena-upstream",
    "port": null,
    "protocol": "http",
    "path": "/athena"
  }'

# Update Oracle service
curl -sf -X PATCH "${KONG_ADMIN}/services/oracle-service" \
  -H "Content-Type: application/json" \
  -d '{
    "host": "oracle-upstream",
    "port": null,
    "protocol": "http",
    "path": "/oracle"
  }'

# Update AgencyHeight services (both authenticated and public)
# Note: no path — the /agencyheight prefix is stripped by route/pre-function
for svc in agencyheight-service agencyheight-public-service; do
  curl -sf -X PATCH "${KONG_ADMIN}/services/${svc}" \
    -H "Content-Type: application/json" \
    -d '{
      "host": "agencyheight-upstream",
      "port": null,
      "protocol": "http"
    }'
done
```

> When a Kong service's `host` matches an upstream name, Kong uses
> that upstream's targets and load balancing instead of DNS resolution.

### Step 6: Verify Health

```bash
# Check upstream health (shows each target + status)
curl -s "${KONG_ADMIN}/upstreams/athena-upstream/health" | jq .
curl -s "${KONG_ADMIN}/upstreams/oracle-upstream/health" | jq .
curl -s "${KONG_ADMIN}/upstreams/agencyheight-upstream/health" | jq .

# Expected output:
# {
#   "data": [
#     { "target": "10.0.1.5:8099", "health": "HEALTHY", "weight": 100 },
#     { "target": "10.0.1.12:8099", "health": "HEALTHY", "weight": 100 }
#   ]
# }
```

### Step 7: Remove hn-alb from the Data Path

Once Kong upstreams are working and healthy:

1. **Remove Athena/Oracle listener rules from hn-alb** — No traffic flows through hn-alb for these services
2. **Remove Athena/Oracle target groups from hn-alb** — Clean up unused resources
3. **Keep hn-alb for services not yet migrated to Kong** — Phase 2 services still need it

> **Do NOT decommission hn-alb until all services are behind Kong.**

---

## Decision Matrix

### Which approach to use when

| Scenario | Approach | Why |
|----------|----------|-----|
| Day 1, proving Kong works | Transitional (Kong → hn-alb) | Zero changes to existing infra, validate quickly |
| Week 2+, Kong is stable | **Recommended (Kong upstreams + Cloud Map)** | Full Kong LB, remove extra hop, lower latency |
| Existing services not yet on Kong | Keep on hn-alb directly | Don't disrupt what's working |
| SaaS upstream targets (e.g. EZLynx API) | Kong service with direct HTTPS host | No Cloud Map needed for external APIs |

### Load balancing algorithm selection

| Algorithm | Use case |
|-----------|----------|
| `round-robin` (default) | Most services — even distribution |
| `least-connections` | Long-lived requests (WebSocket, streaming) |
| `consistent-hashing` | Cache-heavy services — same user hits same backend |
| `latency` | Multi-AZ deployments — prefer closest target |

### Health check tuning

| Setting | Staging | Production |
|---------|---------|------------|
| Active check interval (healthy) | 30s | 10s |
| Active check interval (unhealthy) | 10s | 5s |
| Successes to mark healthy | 1 | 2 |
| Failures to mark unhealthy | 2 | 3 |
| Passive (circuit breaker) | Enabled | Enabled |
| Cloud Map DNS TTL | 30s | 10s |

### Cost comparison (estimated, per environment)

| Component | Current (hn-alb only) | Transitional (Kong + hn-alb) | Recommended (Kong + Cloud Map) |
|-----------|----------------------|------------------------------|-------------------------------|
| ALB hours | 1 ALB | 3 ALBs (proxy + admin + hn-alb) | 2 ALBs (proxy + admin) |
| ALB LCUs (data processed) | All traffic | All traffic x2 (hn-alb still processes) | All traffic x1 |
| Cloud Map | $0 | $0 | ~$0.50/mo per service |
| RDS (Kong DB) | $0 | ~$15-30/mo | ~$15-30/mo |
| **Extra latency** | Baseline | +5-15ms | +2-5ms |

---

## Migration Path: Transitional → Recommended

```
Week 1:  Deploy Kong with Kong → hn-alb (transitional)
         Validate auth, rate limiting, logging work correctly

Week 2:  Set up Cloud Map namespace + register Athena service
         Create Kong upstream for Athena with health checks
         Switch Athena service from hn-alb to upstream target
         Monitor for 24 hours

Week 3:  Repeat for Oracle
         Remove Athena/Oracle listener rules from hn-alb

Week 4:  Repeat for AgencyHeight
         Both agencyheight-service and agencyheight-public-service
         point to agencyheight-upstream
         Remove /api/v1/* listener rule from hn-alb

Week 5+: Migrate remaining services (Phase 2)
         Each service: add Cloud Map → create upstream → switch → remove from hn-alb

Final:   All services on Kong upstreams
         hn-alb decommissioned (or kept internal-only for legacy)
```

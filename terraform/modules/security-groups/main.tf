# =============================================================================
# Security Groups — Kong Gateway, Kong ALB, Kong RDS
# =============================================================================

# --- Kong ALB Security Group ---
resource "aws_security_group" "kong_alb" {
  name        = "${var.name_prefix}-kong-alb-sg"
  description = "Security group for Kong API Gateway ALB"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-kong-alb-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.kong_alb.id
  description       = "HTTPS from allowed CIDRs"
  cidr_ipv4         = var.alb_ingress_cidr
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  count             = var.allow_http ? 1 : 0
  security_group_id = aws_security_group.kong_alb.id
  description       = "HTTP (redirect to HTTPS)"
  cidr_ipv4         = var.alb_ingress_cidr
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_kong" {
  security_group_id            = aws_security_group.kong_alb.id
  description                  = "ALB to Kong proxy port"
  referenced_security_group_id = aws_security_group.kong_gateway.id
  from_port                    = var.kong_proxy_port
  to_port                      = var.kong_proxy_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_kong_status" {
  security_group_id            = aws_security_group.kong_alb.id
  description                  = "ALB health check to Kong status port"
  referenced_security_group_id = aws_security_group.kong_gateway.id
  from_port                    = var.kong_status_port
  to_port                      = var.kong_status_port
  ip_protocol                  = "tcp"
}

# --- Kong Admin ALB Security Group (internal only) ---
resource "aws_security_group" "kong_admin_alb" {
  name        = "${var.name_prefix}-kong-admin-alb-sg"
  description = "Security group for Kong Admin API ALB (internal)"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-kong-admin-alb-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "admin_alb_https" {
  security_group_id = aws_security_group.kong_admin_alb.id
  description       = "HTTPS from VPC CIDR only"
  cidr_ipv4         = var.vpc_cidr
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "admin_alb_to_kong" {
  security_group_id            = aws_security_group.kong_admin_alb.id
  description                  = "Admin ALB to Kong admin port"
  referenced_security_group_id = aws_security_group.kong_gateway.id
  from_port                    = var.kong_admin_port
  to_port                      = var.kong_admin_port
  ip_protocol                  = "tcp"
}

# --- Kong Gateway ECS Tasks Security Group ---
resource "aws_security_group" "kong_gateway" {
  name        = "${var.name_prefix}-kong-gateway-sg"
  description = "Security group for Kong Gateway ECS tasks"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-kong-gateway-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "kong_from_alb" {
  security_group_id            = aws_security_group.kong_gateway.id
  description                  = "Proxy traffic from Kong ALB"
  referenced_security_group_id = aws_security_group.kong_alb.id
  from_port                    = var.kong_proxy_port
  to_port                      = var.kong_proxy_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "kong_admin_from_alb" {
  security_group_id            = aws_security_group.kong_gateway.id
  description                  = "Admin traffic from Admin ALB"
  referenced_security_group_id = aws_security_group.kong_admin_alb.id
  from_port                    = var.kong_admin_port
  to_port                      = var.kong_admin_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "kong_status_from_alb" {
  security_group_id            = aws_security_group.kong_gateway.id
  description                  = "Health check from Kong proxy ALB to status port"
  referenced_security_group_id = aws_security_group.kong_alb.id
  from_port                    = var.kong_status_port
  to_port                      = var.kong_status_port
  ip_protocol                  = "tcp"
}

# Kong -> existing ALB (hn-alb-*) on HTTPS :443
# In Phase 1, Kong proxies to services via the existing shared ALB.
# The ALB's own security group must also allow inbound from this SG.
resource "aws_vpc_security_group_egress_rule" "kong_to_existing_alb" {
  count = var.existing_alb_security_group_id != "" ? 1 : 0

  security_group_id            = aws_security_group.kong_gateway.id
  description                  = "Kong to existing ALB (hn-alb) on HTTPS"
  referenced_security_group_id = var.existing_alb_security_group_id
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
}

# Kong -> upstream services directly (Phase 2: ECS Service Discovery)
# Only needed when bypassing hn-alb. Keep for future use.
resource "aws_vpc_security_group_egress_rule" "kong_to_upstream_direct" {
  for_each = toset([for p in var.upstream_ports : tostring(p)])

  security_group_id = aws_security_group.kong_gateway.id
  description       = "Kong to upstream service port ${each.value} (direct/Service Discovery)"
  cidr_ipv4         = var.vpc_cidr
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  ip_protocol       = "tcp"
}

# Kong -> RDS PostgreSQL
resource "aws_vpc_security_group_egress_rule" "kong_to_rds" {
  security_group_id            = aws_security_group.kong_gateway.id
  description                  = "Kong to PostgreSQL"
  referenced_security_group_id = aws_security_group.kong_rds.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
}

# Kong -> HTTPS (for external/SaaS upstream targets and general outbound)
# Also covers hn-alb when existing_alb_security_group_id is not provided
resource "aws_vpc_security_group_egress_rule" "kong_to_https" {
  security_group_id = aws_security_group.kong_gateway.id
  description       = "HTTPS outbound (external APIs, SaaS, fallback for ALB)"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

# Kong -> DNS resolution
resource "aws_vpc_security_group_egress_rule" "kong_to_dns_tcp" {
  security_group_id = aws_security_group.kong_gateway.id
  description       = "DNS resolution (TCP)"
  cidr_ipv4         = var.vpc_cidr
  from_port         = 53
  to_port           = 53
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "kong_to_dns_udp" {
  security_group_id = aws_security_group.kong_gateway.id
  description       = "DNS resolution (UDP)"
  cidr_ipv4         = var.vpc_cidr
  from_port         = 53
  to_port           = 53
  ip_protocol       = "udp"
}

# --- Kong Manager GUI (conditional: proxy ALB → ports 8001/8002) ---

resource "aws_vpc_security_group_egress_rule" "alb_to_kong_gui" {
  count                        = var.enable_admin_gui ? 1 : 0
  security_group_id            = aws_security_group.kong_alb.id
  description                  = "ALB to Kong Manager GUI port"
  referenced_security_group_id = aws_security_group.kong_gateway.id
  from_port                    = 8002
  to_port                      = 8002
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "kong_gui_from_alb" {
  count                        = var.enable_admin_gui ? 1 : 0
  security_group_id            = aws_security_group.kong_gateway.id
  description                  = "Kong Manager GUI from proxy ALB"
  referenced_security_group_id = aws_security_group.kong_alb.id
  from_port                    = 8002
  to_port                      = 8002
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_kong_admin_public" {
  count                        = var.enable_admin_gui ? 1 : 0
  security_group_id            = aws_security_group.kong_alb.id
  description                  = "ALB to Kong Admin API (for GUI browser access)"
  referenced_security_group_id = aws_security_group.kong_gateway.id
  from_port                    = var.kong_admin_port
  to_port                      = var.kong_admin_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "kong_admin_from_proxy_alb" {
  count                        = var.enable_admin_gui ? 1 : 0
  security_group_id            = aws_security_group.kong_gateway.id
  description                  = "Admin API from proxy ALB (for GUI browser access)"
  referenced_security_group_id = aws_security_group.kong_alb.id
  from_port                    = var.kong_admin_port
  to_port                      = var.kong_admin_port
  ip_protocol                  = "tcp"
}

# --- RDS Security Group ---
resource "aws_security_group" "kong_rds" {
  name        = "${var.name_prefix}-kong-rds-sg"
  description = "Security group for Kong PostgreSQL RDS"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-kong-rds-sg"
  })
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_kong" {
  security_group_id            = aws_security_group.kong_rds.id
  description                  = "PostgreSQL from Kong Gateway tasks"
  referenced_security_group_id = aws_security_group.kong_gateway.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
}

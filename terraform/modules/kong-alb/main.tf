# =============================================================================
# Kong ALB — Proxy ALB (internet/internal-facing) + Admin ALB (internal only)
# =============================================================================
# Split architecture: public proxy ALB for API traffic, private admin ALB for
# Kong Admin API. Admin API is NEVER exposed to the internet.
# =============================================================================

# --- Proxy ALB (internet-facing or internal, controlled by var.internal) ---
resource "aws_lb" "kong_proxy" {
  name               = "${var.name_prefix}-kong-proxy"
  internal           = var.internal
  load_balancer_type = "application"
  security_groups    = [var.proxy_alb_security_group_id]
  subnets            = var.public_subnet_ids

  enable_deletion_protection = var.environment == "production"

  access_logs {
    bucket  = var.access_logs_bucket
    prefix  = "kong-proxy"
    enabled = var.access_logs_bucket != ""
  }

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-kong-proxy-alb"
  })
}

resource "aws_lb_target_group" "kong_proxy" {
  name        = "${var.name_prefix}-kong-proxy-tg"
  port        = var.kong_proxy_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    enabled             = true
    path                = "/status"
    port                = "8100"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  deregistration_delay = 30

  tags = var.tags
}

resource "aws_lb_listener" "kong_proxy_https" {
  load_balancer_arn = aws_lb.kong_proxy.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.kong_proxy.arn
  }

  tags = var.tags
}

resource "aws_lb_listener" "kong_proxy_http_redirect" {
  load_balancer_arn = aws_lb.kong_proxy.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }

  tags = var.tags
}

# --- Admin ALB (always internal) ---
resource "aws_lb" "kong_admin" {
  name               = "${var.name_prefix}-kong-admin"
  internal           = true
  load_balancer_type = "application"
  security_groups    = [var.admin_alb_security_group_id]
  subnets            = var.private_subnet_ids

  enable_deletion_protection = false

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-kong-admin-alb"
  })
}

resource "aws_lb_target_group" "kong_admin" {
  name        = "${var.name_prefix}-kong-admin-tg"
  port        = var.kong_admin_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    enabled             = true
    path                = "/status"
    port                = tostring(var.kong_admin_port)
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  deregistration_delay = 15

  tags = var.tags
}

resource "aws_lb_listener" "kong_admin_https" {
  load_balancer_arn = aws_lb.kong_admin.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.kong_admin.arn
  }

  tags = var.tags
}

# --- Additional SSL certificate for *.agencyheight.com (GUI domains) ---

resource "aws_lb_listener_certificate" "agencyheight_wildcard" {
  count           = var.enable_admin_gui && var.agencyheight_acm_certificate_arn != "" ? 1 : 0
  listener_arn    = aws_lb_listener.kong_proxy_https.arn
  certificate_arn = var.agencyheight_acm_certificate_arn
}

# --- Kong Manager GUI (on proxy ALB, behind host-based routing) ---

resource "aws_lb_target_group" "kong_gui" {
  count       = var.enable_admin_gui ? 1 : 0
  name        = "${var.name_prefix}-kong-gui-tg"
  port        = 8002
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    enabled             = true
    path                = "/"
    port                = "8002"
    protocol            = "HTTP"
    matcher             = "200,301,302"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  deregistration_delay = 15
  tags                 = var.tags
}

resource "aws_lb_listener_rule" "kong_gui" {
  count        = var.enable_admin_gui ? 1 : 0
  listener_arn = aws_lb_listener.kong_proxy_https.arn
  priority     = 10

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.kong_gui[0].arn
  }

  condition {
    host_header {
      values = [var.admin_gui_domain]
    }
  }

  dynamic "condition" {
    for_each = length(var.admin_gui_allowed_cidrs) > 0 ? [1] : []
    content {
      source_ip {
        values = var.admin_gui_allowed_cidrs
      }
    }
  }

  tags = var.tags
}

# Admin API accessible from browser (for Kong Manager GUI API calls)
resource "aws_lb_target_group" "kong_admin_public" {
  count       = var.enable_admin_gui ? 1 : 0
  name        = "${var.name_prefix}-kong-apub-tg"
  port        = var.kong_admin_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    enabled             = true
    path                = "/status"
    port                = tostring(var.kong_admin_port)
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  deregistration_delay = 15
  tags                 = var.tags
}

resource "aws_lb_listener_rule" "kong_admin_public" {
  count        = var.enable_admin_gui ? 1 : 0
  listener_arn = aws_lb_listener.kong_proxy_https.arn
  priority     = 11

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.kong_admin_public[0].arn
  }

  condition {
    host_header {
      values = [var.admin_gui_api_domain]
    }
  }

  dynamic "condition" {
    for_each = length(var.admin_gui_allowed_cidrs) > 0 ? [1] : []
    content {
      source_ip {
        values = var.admin_gui_allowed_cidrs
      }
    }
  }

  tags = var.tags
}

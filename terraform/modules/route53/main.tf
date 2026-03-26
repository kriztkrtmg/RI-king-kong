# =============================================================================
# Route53 — DNS Records for Kong Gateway
# =============================================================================
# Creates alias records pointing to the Kong proxy and admin ALBs.
# =============================================================================

data "aws_route53_zone" "main" {
  name         = var.hosted_zone_name
  private_zone = false
}

resource "aws_route53_record" "kong_proxy" {
  zone_id = data.aws_route53_zone.main.zone_id
  name    = var.kong_proxy_domain
  type    = "A"

  alias {
    name                   = var.proxy_alb_dns_name
    zone_id                = var.proxy_alb_zone_id
    evaluate_target_health = true
  }
}

resource "aws_route53_record" "kong_admin" {
  zone_id = data.aws_route53_zone.main.zone_id
  name    = var.kong_admin_domain
  type    = "A"

  alias {
    name                   = var.admin_alb_dns_name
    zone_id                = var.admin_alb_zone_id
    evaluate_target_health = true
  }
}

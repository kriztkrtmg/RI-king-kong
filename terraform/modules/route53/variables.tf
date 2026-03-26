variable "hosted_zone_name" {
  description = "Route53 hosted zone domain (e.g. joinhobnob.com)"
  type        = string
}

variable "kong_proxy_domain" {
  description = "FQDN for Kong proxy (e.g. api-gw.joinhobnob.com)"
  type        = string
}

variable "kong_admin_domain" {
  description = "FQDN for Kong admin (e.g. kong-admin.internal.joinhobnob.com)"
  type        = string
}

variable "proxy_alb_dns_name" {
  type = string
}

variable "proxy_alb_zone_id" {
  type = string
}

variable "admin_alb_dns_name" {
  type = string
}

variable "admin_alb_zone_id" {
  type = string
}

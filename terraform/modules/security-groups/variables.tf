variable "name_prefix" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  description = "VPC CIDR block (for inter-service and admin access rules)"
  type        = string
}

variable "alb_ingress_cidr" {
  description = "CIDR allowed to reach the Kong proxy ALB (0.0.0.0/0 for internet-facing, VPC CIDR for internal)"
  type        = string
  default     = "0.0.0.0/0"
}

variable "allow_http" {
  description = "Allow HTTP on ALB (for redirect to HTTPS)"
  type        = bool
  default     = true
}

variable "kong_proxy_port" {
  type    = number
  default = 8000
}

variable "kong_admin_port" {
  type    = number
  default = 8001
}

variable "upstream_ports" {
  description = "Ports of upstream services Kong will proxy to (Phase 2: direct/Service Discovery)"
  type        = list(number)
  default     = [8080, 8098, 8099]
}

variable "existing_alb_security_group_id" {
  description = "Security group ID of the existing shared ALB (hn-alb-*). Kong needs egress to this on :443."
  type        = string
  default     = ""
}

variable "kong_status_port" {
  description = "Kong status API port (used for ALB health checks)"
  type        = number
  default     = 8100
}

variable "enable_admin_gui" {
  description = "Enable security group rules for Kong Manager GUI (ports 8001/8002 from proxy ALB)"
  type        = bool
  default     = false
}

variable "tags" {
  type    = map(string)
  default = {}
}

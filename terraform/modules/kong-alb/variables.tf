variable "name_prefix" {
  type = string
}

variable "environment" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  description = "Public subnets for the internet-facing proxy ALB"
  type        = list(string)
}

variable "private_subnet_ids" {
  description = "Private subnets for the internal admin ALB"
  type        = list(string)
}

variable "proxy_alb_security_group_id" {
  type = string
}

variable "admin_alb_security_group_id" {
  type = string
}

variable "acm_certificate_arn" {
  description = "ACM certificate ARN for HTTPS listeners"
  type        = string
}

variable "internal" {
  description = "Whether the proxy ALB is internal (true) or internet-facing (false)"
  type        = bool
  default     = false
}

variable "kong_proxy_port" {
  type    = number
  default = 8000
}

variable "kong_admin_port" {
  type    = number
  default = 8001
}

variable "access_logs_bucket" {
  description = "S3 bucket for ALB access logs (empty to disable)"
  type        = string
  default     = ""
}

variable "tags" {
  type    = map(string)
  default = {}
}

# --- Kong Manager GUI ---

variable "enable_admin_gui" {
  description = "Enable Kong Manager GUI on the proxy ALB"
  type        = bool
  default     = false
}

variable "admin_gui_domain" {
  description = "Domain for Kong Manager GUI (e.g., kong-staging.agencyheight.com)"
  type        = string
  default     = ""
}

variable "admin_gui_api_domain" {
  description = "Domain for Kong Admin API browser access (e.g., kong-api-staging.agencyheight.com)"
  type        = string
  default     = ""
}

variable "admin_gui_allowed_cidrs" {
  description = "IP CIDRs allowed to access Kong Manager GUI and Admin API (empty = no restriction)"
  type        = list(string)
  default     = []
}

variable "agencyheight_acm_certificate_arn" {
  description = "ACM certificate ARN for *.agencyheight.com (needed for GUI domains)"
  type        = string
  default     = ""
}

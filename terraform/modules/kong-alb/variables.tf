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

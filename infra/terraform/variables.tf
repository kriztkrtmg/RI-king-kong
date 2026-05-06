# --- Core ---

variable "environment" {
  description = "Environment name (dev, staging, production)"
  type        = string
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

# --- Shared Infrastructure ---

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "public_subnet_ids" {
  description = "Public subnets for the internet-facing Kong proxy ALB"
  type        = list(string)
}

variable "private_subnet_ids" {
  description = "Private subnets for ECS tasks, RDS, and internal admin ALB"
  type        = list(string)
}

variable "ecs_cluster_arn" {
  type = string
}

variable "ecs_cluster_name" {
  type = string
}

variable "acm_certificate_arn" {
  description = "ACM certificate for *.joinhobnob.com (or specific Kong domains)"
  type        = string
}

# --- Kong ---

variable "kong_image" {
  description = "Kong Gateway Docker image (e.g. kong:3.9)"
  type        = string
  default     = "kong:3.9"
}

variable "kong_log_level" {
  description = "Kong log level (debug, info, notice, warn, error, crit)"
  type        = string
  default     = "notice"
}

variable "kong_proxy_domain" {
  description = "Domain for Kong proxy endpoint"
  type        = string
}

variable "kong_admin_domain" {
  description = "Domain for Kong admin endpoint (internal)"
  type        = string
}

variable "hosted_zone_name" {
  description = "Route53 hosted zone (e.g. joinhobnob.com)"
  type        = string
  default     = "joinhobnob.com"
}

# --- Networking ---

variable "existing_alb_security_group_id" {
  description = "Security group ID of the existing shared ALB (hn-alb). Required for Kong to reach upstream services via the existing ALB."
  type        = string
  default     = ""
}

variable "proxy_alb_internal" {
  description = "Whether the proxy ALB is internal (true) or internet-facing (false)"
  type        = bool
  default     = false
}

variable "access_logs_bucket" {
  description = "S3 bucket for ALB access logs (empty to disable)"
  type        = string
  default     = ""
}

# --- ECS Sizing ---

variable "task_cpu" {
  description = "CPU units (256 = 0.25 vCPU, 512 = 0.5 vCPU, 1024 = 1 vCPU)"
  type        = number
  default     = 256
}

variable "task_memory" {
  description = "Memory in MB"
  type        = number
  default     = 512
}

variable "desired_count" {
  type    = number
  default = 1
}

variable "autoscaling_min" {
  type    = number
  default = 1
}

variable "autoscaling_max" {
  type    = number
  default = 1
}

# --- Database ---

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "db_allocated_storage" {
  description = "Initial storage allocation in GB"
  type        = number
  default     = 20
}

variable "db_max_allocated_storage" {
  description = "Maximum storage for autoscaling in GB"
  type        = number
  default     = 100
}

variable "db_multi_az" {
  description = "Enable Multi-AZ deployment for HA"
  type        = bool
  default     = false
}

# --- Observability ---

variable "log_retention_days" {
  type    = number
  default = 7
}

variable "enable_ecs_exec" {
  description = "Enable ECS Exec for debugging"
  type        = bool
  default     = true
}

# --- Kong Manager GUI ---

variable "enable_admin_gui" {
  description = "Enable Kong Manager GUI"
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
  description = "ACM certificate for *.agencyheight.com (for GUI domains on proxy ALB)"
  type        = string
  default     = ""
}

variable "aght_acm_certificate_arn" {
  description = "ACM certificate for aght.us / *.aght.us (short URL domain on proxy ALB)"
  type        = string
  default     = ""
}

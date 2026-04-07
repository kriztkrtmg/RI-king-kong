variable "name_prefix" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "aws_account_id" {
  type = string
}

variable "cluster_arn" {
  description = "ARN of the existing ECS cluster"
  type        = string
}

variable "cluster_name" {
  description = "Name of the existing ECS cluster"
  type        = string
}

variable "kong_image" {
  description = "Kong Gateway Docker image (e.g. kong:3.9)"
  type        = string
  default     = "kong:3.9"
}

variable "kong_proxy_port" {
  type    = number
  default = 8000
}

variable "kong_admin_port" {
  type    = number
  default = 8001
}

variable "kong_log_level" {
  description = "Kong log level (debug, info, notice, warn, error, crit)"
  type        = string
  default     = "notice"
}

# --- Database ---
variable "db_host" {
  type = string
}

variable "db_port" {
  type    = number
  default = 5432
}

variable "db_name" {
  type    = string
  default = "kong"
}

variable "db_username" {
  type    = string
  default = "kong"
}

variable "db_credentials_secret_arn" {
  description = "Secrets Manager ARN for the Kong DB credentials"
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR (for KONG_TRUSTED_IPS)"
  type        = string
}

# --- Compute ---
variable "task_cpu" {
  description = "CPU units (512 = 0.5 vCPU, 1024 = 1 vCPU)"
  type        = number
  default     = 1024
}

variable "task_memory" {
  description = "Memory in MB"
  type        = number
  default     = 2048
}

variable "desired_count" {
  type    = number
  default = 2
}

variable "autoscaling_min" {
  type    = number
  default = 2
}

variable "autoscaling_max" {
  type    = number
  default = 6
}

# --- Networking ---
variable "private_subnet_ids" {
  type = list(string)
}

variable "kong_security_group_id" {
  type = string
}

variable "proxy_target_group_arn" {
  type = string
}

variable "admin_target_group_arn" {
  type = string
}

variable "proxy_alb_arn_suffix" {
  description = "ALB + TG ARN suffix for autoscaling metric"
  type        = string
  default     = ""
}

# --- Observability ---
variable "log_retention_days" {
  type    = number
  default = 30
}

variable "enable_ecs_exec" {
  description = "Enable ECS Exec for debugging"
  type        = bool
  default     = false
}

variable "tags" {
  type    = map(string)
  default = {}
}

# --- Kong Manager GUI ---

variable "enable_admin_gui" {
  description = "Enable Kong Manager GUI on port 8002"
  type        = bool
  default     = false
}

variable "admin_gui_url" {
  description = "Public URL for Kong Manager GUI (e.g., https://kong-staging.agencyheight.com)"
  type        = string
  default     = ""
}

variable "admin_gui_api_url" {
  description = "URL the GUI uses to reach the Admin API from the browser (e.g., https://kong-api-staging.agencyheight.com)"
  type        = string
  default     = ""
}

variable "gui_target_group_arn" {
  description = "Target group ARN for Kong Manager GUI (port 8002)"
  type        = string
  default     = ""
}

variable "admin_public_target_group_arn" {
  description = "Target group ARN for Kong Admin API via proxy ALB (browser access for GUI)"
  type        = string
  default     = ""
}

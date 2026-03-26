# =============================================================================
# Production Environment — Kong API Gateway
# =============================================================================
# HA-optimized: Multi-AZ RDS, 2+ gateway tasks, on-demand Fargate.
# =============================================================================

terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  backend "s3" {
    bucket       = "kong-tfstate-108362741642"
    key          = "production/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "kong-gateway"
      Environment = "production"
      ManagedBy   = "terraform"
    }
  }
}

# --- Variables ---

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "aws_account_id" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "ecs_cluster_arn" {
  type = string
}

variable "ecs_cluster_name" {
  type = string
}

variable "acm_certificate_arn" {
  type = string
}

variable "hosted_zone_name" {
  type    = string
  default = "joinhobnob.com"
}

variable "kong_proxy_domain" {
  type    = string
  default = "api-gw.joinhobnob.com"
}

variable "kong_admin_domain" {
  type    = string
  default = "kong-admin.joinhobnob.com"
}

variable "kong_image" {
  type    = string
  default = "kong:3.9"
}

variable "access_logs_bucket" {
  description = "S3 bucket for ALB access logs"
  type        = string
  default     = ""
}

variable "existing_alb_security_group_id" {
  description = "Security group ID of the existing shared ALB (hn-alb-production). Required for Kong to reach upstream services via the existing ALB."
  type        = string
  default     = ""
}

locals {
  name_prefix = "kong-production"
  tags = {
    Project     = "kong-gateway"
    Environment = "production"
  }
}

# --- Security Groups ---

module "security_groups" {
  source = "../../modules/security-groups"

  name_prefix                    = local.name_prefix
  vpc_id                         = var.vpc_id
  vpc_cidr                       = var.vpc_cidr
  alb_ingress_cidr               = "0.0.0.0/0"
  upstream_ports                 = [8080, 8098, 8099]
  existing_alb_security_group_id = var.existing_alb_security_group_id
  tags                           = local.tags
}

# --- RDS PostgreSQL (Multi-AZ) ---

module "rds" {
  source = "../../modules/rds"

  name_prefix              = local.name_prefix
  environment              = "production"
  vpc_id                   = var.vpc_id
  private_subnet_ids       = var.private_subnet_ids
  db_security_group_id     = module.security_groups.kong_rds_security_group_id
  db_instance_class        = "db.t4g.small"
  db_allocated_storage     = 50
  db_max_allocated_storage = 200
  multi_az                 = true
  tags                     = local.tags
}

# --- Kong ALBs ---

module "kong_alb" {
  source = "../../modules/kong-alb"

  name_prefix                 = local.name_prefix
  environment                 = "production"
  vpc_id                      = var.vpc_id
  public_subnet_ids           = var.public_subnet_ids
  private_subnet_ids          = var.private_subnet_ids
  proxy_alb_security_group_id = module.security_groups.kong_alb_security_group_id
  admin_alb_security_group_id = module.security_groups.kong_admin_alb_security_group_id
  acm_certificate_arn         = var.acm_certificate_arn
  internal                    = false
  access_logs_bucket          = var.access_logs_bucket
  tags                        = local.tags
}

# --- Kong ECS ---

module "kong_ecs" {
  source = "../../modules/kong-ecs"

  name_prefix    = local.name_prefix
  aws_region     = var.aws_region
  aws_account_id = var.aws_account_id
  cluster_arn    = var.ecs_cluster_arn
  cluster_name   = var.ecs_cluster_name

  kong_image     = var.kong_image
  kong_log_level = "notice"

  db_host                   = module.rds.db_address
  db_port                   = module.rds.db_port
  db_name                   = module.rds.db_name
  db_credentials_secret_arn = module.rds.db_credentials_secret_arn

  vpc_cidr = var.vpc_cidr

  task_cpu    = 1024
  task_memory = 2048

  desired_count   = 2
  autoscaling_min = 2
  autoscaling_max = 8

  private_subnet_ids     = var.private_subnet_ids
  kong_security_group_id = module.security_groups.kong_gateway_security_group_id
  proxy_target_group_arn = module.kong_alb.proxy_target_group_arn
  admin_target_group_arn = module.kong_alb.admin_target_group_arn
  proxy_alb_arn_suffix   = module.kong_alb.proxy_alb_arn_suffix

  log_retention_days = 90
  enable_ecs_exec    = false

  tags = local.tags
}

# --- Route53 ---

module "route53" {
  source = "../../modules/route53"

  hosted_zone_name   = var.hosted_zone_name
  kong_proxy_domain  = var.kong_proxy_domain
  kong_admin_domain  = var.kong_admin_domain
  proxy_alb_dns_name = module.kong_alb.proxy_alb_dns_name
  proxy_alb_zone_id  = module.kong_alb.proxy_alb_zone_id
  admin_alb_dns_name = module.kong_alb.admin_alb_dns_name
  admin_alb_zone_id  = module.kong_alb.admin_alb_zone_id
}

# --- Outputs ---

output "kong_proxy_url" {
  value = "https://${module.route53.kong_proxy_fqdn}"
}

output "kong_admin_url" {
  value = "https://${module.route53.kong_admin_fqdn}"
}

output "kong_proxy_alb_dns" {
  value = module.kong_alb.proxy_alb_dns_name
}

output "rds_endpoint" {
  value = module.rds.db_endpoint
}

output "migrations_task_arn" {
  value = module.kong_ecs.migrations_task_definition_arn
}

output "gateway_service_name" {
  value = module.kong_ecs.gateway_service_name
}

output "kong_gateway_sg_id" {
  description = "Kong gateway ECS tasks security group (needed to add inbound rule on hn-alb SG)"
  value       = module.security_groups.kong_gateway_security_group_id
}

output "ecs_cluster_name" {
  value = var.ecs_cluster_name
}

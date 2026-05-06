# =============================================================================
# Kong API Gateway — Module Instantiation
# =============================================================================

# --- Security Groups ---

module "security_groups" {
  source = "../../terraform/modules/security-groups"

  name_prefix                    = local.name_prefix
  vpc_id                         = var.vpc_id
  vpc_cidr                       = var.vpc_cidr
  alb_ingress_cidr               = "0.0.0.0/0"
  upstream_ports                 = [8080, 8098, 8099]
  existing_alb_security_group_id = var.existing_alb_security_group_id
  enable_admin_gui               = var.enable_admin_gui
  tags                           = local.tags
}

# --- RDS PostgreSQL ---

module "rds" {
  source = "../../terraform/modules/rds"

  name_prefix              = local.name_prefix
  environment              = var.environment
  vpc_id                   = var.vpc_id
  private_subnet_ids       = var.private_subnet_ids
  db_security_group_id     = module.security_groups.kong_rds_security_group_id
  db_instance_class        = var.db_instance_class
  db_allocated_storage     = var.db_allocated_storage
  db_max_allocated_storage = var.db_max_allocated_storage
  multi_az                 = var.db_multi_az
  tags                     = local.tags
}

# --- Kong ALBs (Proxy + Admin) ---

module "kong_alb" {
  source = "../../terraform/modules/kong-alb"

  name_prefix                 = local.name_prefix
  environment                 = var.environment
  vpc_id                      = var.vpc_id
  public_subnet_ids           = var.public_subnet_ids
  private_subnet_ids          = var.private_subnet_ids
  proxy_alb_security_group_id = module.security_groups.kong_alb_security_group_id
  admin_alb_security_group_id = module.security_groups.kong_admin_alb_security_group_id
  acm_certificate_arn         = var.acm_certificate_arn
  internal                    = var.proxy_alb_internal
  access_logs_bucket          = var.access_logs_bucket
  enable_admin_gui                 = var.enable_admin_gui
  admin_gui_domain                 = var.admin_gui_domain
  admin_gui_api_domain             = var.admin_gui_api_domain
  admin_gui_allowed_cidrs          = var.admin_gui_allowed_cidrs
  agencyheight_acm_certificate_arn = var.agencyheight_acm_certificate_arn
  tags                             = local.tags
}

# --- Kong ECS (Gateway + Migrations) ---

module "kong_ecs" {
  source = "../../terraform/modules/kong-ecs"

  name_prefix    = local.name_prefix
  aws_region     = var.aws_region
  aws_account_id = local.aws_account_id
  cluster_arn    = var.ecs_cluster_arn
  cluster_name   = var.ecs_cluster_name

  kong_image     = var.kong_image
  kong_log_level = var.kong_log_level

  db_host                   = module.rds.db_address
  db_port                   = module.rds.db_port
  db_name                   = module.rds.db_name
  db_credentials_secret_arn = module.rds.db_credentials_secret_arn

  vpc_cidr = var.vpc_cidr

  task_cpu    = var.task_cpu
  task_memory = var.task_memory

  desired_count   = var.desired_count
  autoscaling_min = var.autoscaling_min
  autoscaling_max = var.autoscaling_max

  private_subnet_ids     = var.private_subnet_ids
  kong_security_group_id = module.security_groups.kong_gateway_security_group_id
  proxy_target_group_arn = module.kong_alb.proxy_target_group_arn
  admin_target_group_arn = module.kong_alb.admin_target_group_arn
  proxy_alb_arn_suffix   = module.kong_alb.proxy_alb_arn_suffix

  enable_admin_gui     = var.enable_admin_gui
  admin_gui_url        = var.enable_admin_gui ? "https://${var.admin_gui_domain}" : ""
  admin_gui_api_url    = var.enable_admin_gui ? "https://${var.admin_gui_api_domain}" : ""
  gui_target_group_arn          = module.kong_alb.gui_target_group_arn
  admin_public_target_group_arn = module.kong_alb.admin_public_target_group_arn

  log_retention_days = var.log_retention_days
  enable_ecs_exec    = var.enable_ecs_exec

  tags = local.tags
}

# --- Additional SSL certificate for aght.us / *.aght.us (short URL domain) ---

resource "aws_lb_listener_certificate" "aght_us" {
  count           = var.aght_acm_certificate_arn != "" ? 1 : 0
  listener_arn    = module.kong_alb.proxy_listener_arn
  certificate_arn = var.aght_acm_certificate_arn
}

# --- Route53 ---

module "route53" {
  source = "../../terraform/modules/route53"

  hosted_zone_name   = var.hosted_zone_name
  kong_proxy_domain  = var.kong_proxy_domain
  kong_admin_domain  = var.kong_admin_domain
  proxy_alb_dns_name = module.kong_alb.proxy_alb_dns_name
  proxy_alb_zone_id  = module.kong_alb.proxy_alb_zone_id
  admin_alb_dns_name = module.kong_alb.admin_alb_dns_name
  admin_alb_zone_id  = module.kong_alb.admin_alb_zone_id
}

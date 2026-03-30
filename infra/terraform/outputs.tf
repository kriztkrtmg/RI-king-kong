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

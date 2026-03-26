output "kong_alb_security_group_id" {
  value = aws_security_group.kong_alb.id
}

output "kong_admin_alb_security_group_id" {
  value = aws_security_group.kong_admin_alb.id
}

output "kong_gateway_security_group_id" {
  value = aws_security_group.kong_gateway.id
}

output "kong_rds_security_group_id" {
  value = aws_security_group.kong_rds.id
}

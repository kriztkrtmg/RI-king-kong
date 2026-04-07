output "proxy_alb_arn" {
  value = aws_lb.kong_proxy.arn
}

output "proxy_alb_dns_name" {
  value = aws_lb.kong_proxy.dns_name
}

output "proxy_alb_zone_id" {
  value = aws_lb.kong_proxy.zone_id
}

output "proxy_alb_arn_suffix" {
  value = "${aws_lb.kong_proxy.arn_suffix}/${aws_lb_target_group.kong_proxy.arn_suffix}"
}

output "proxy_target_group_arn" {
  value = aws_lb_target_group.kong_proxy.arn
}

output "admin_alb_arn" {
  value = aws_lb.kong_admin.arn
}

output "admin_alb_dns_name" {
  value = aws_lb.kong_admin.dns_name
}

output "admin_alb_zone_id" {
  value = aws_lb.kong_admin.zone_id
}

output "admin_target_group_arn" {
  value = aws_lb_target_group.kong_admin.arn
}

output "proxy_listener_arn" {
  value = aws_lb_listener.kong_proxy_https.arn
}

output "gui_target_group_arn" {
  value = var.enable_admin_gui ? aws_lb_target_group.kong_gui[0].arn : ""
}

output "admin_public_target_group_arn" {
  value = var.enable_admin_gui ? aws_lb_target_group.kong_admin_public[0].arn : ""
}

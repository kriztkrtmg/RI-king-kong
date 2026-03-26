output "kong_proxy_fqdn" {
  value = aws_route53_record.kong_proxy.fqdn
}

output "kong_admin_fqdn" {
  value = aws_route53_record.kong_admin.fqdn
}

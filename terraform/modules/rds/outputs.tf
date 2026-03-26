output "db_endpoint" {
  description = "RDS instance endpoint (host:port)"
  value       = aws_db_instance.kong.endpoint
}

output "db_address" {
  description = "RDS instance hostname"
  value       = aws_db_instance.kong.address
}

output "db_port" {
  description = "RDS instance port"
  value       = aws_db_instance.kong.port
}

output "db_name" {
  description = "Database name"
  value       = aws_db_instance.kong.db_name
}

output "db_credentials_secret_arn" {
  description = "ARN of the Secrets Manager secret containing DB credentials"
  value       = aws_secretsmanager_secret.kong_db.arn
}

output "db_instance_id" {
  description = "RDS instance identifier"
  value       = aws_db_instance.kong.id
}

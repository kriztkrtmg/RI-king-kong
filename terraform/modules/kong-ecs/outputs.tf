output "gateway_service_name" {
  value = aws_ecs_service.kong_gateway.name
}

output "gateway_task_definition_arn" {
  value = aws_ecs_task_definition.kong_gateway.arn
}

output "migrations_task_definition_arn" {
  value = aws_ecs_task_definition.kong_migrations.arn
}

output "migrations_up_task_definition_arn" {
  value = aws_ecs_task_definition.kong_migrations_up.arn
}

output "gateway_log_group" {
  value = aws_cloudwatch_log_group.kong_gateway.name
}

output "migrations_log_group" {
  value = aws_cloudwatch_log_group.kong_migrations.name
}

output "execution_role_arn" {
  value = aws_iam_role.execution.arn
}

output "task_role_arn" {
  value = aws_iam_role.task.arn
}

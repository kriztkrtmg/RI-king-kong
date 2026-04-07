# =============================================================================
# Kong Gateway — ECS Fargate Task Definitions + Service
# =============================================================================
# Two task definitions:
#   1. kong-migrations  — one-shot task that runs `kong migrations bootstrap/up`
#   2. kong-gateway     — long-running proxy + admin API
#
# The migrations task runs BEFORE the gateway service starts (orchestrated
# by CI/CD or the run-migrations.sh script).
# =============================================================================

# --- CloudWatch Log Groups ---
resource "aws_cloudwatch_log_group" "kong_gateway" {
  name              = "/ecs/${var.name_prefix}-gateway"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_cloudwatch_log_group" "kong_migrations" {
  name              = "/ecs/${var.name_prefix}-migrations"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# --- IAM: Execution Role ---
resource "aws_iam_role" "execution" {
  name = "${var.name_prefix}-kong-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "execution_base" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_secrets" {
  name = "${var.name_prefix}-kong-execution-secrets"
  role = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue"
        ]
        Resource = [var.db_credentials_secret_arn]
      },
      {
        Effect = "Allow"
        Action = [
          "ssm:GetParameters",
          "ssm:GetParameter"
        ]
        Resource = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter/${var.name_prefix}/*"
      }
    ]
  })
}

# --- IAM: Task Role ---
resource "aws_iam_role" "task" {
  name = "${var.name_prefix}-kong-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })

  tags = var.tags
}

# ECS Exec for debugging (optional, staging only)
resource "aws_iam_role_policy" "task_ecs_exec" {
  count = var.enable_ecs_exec ? 1 : 0
  name  = "${var.name_prefix}-kong-ecs-exec"
  role  = aws_iam_role.task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ssmmessages:CreateControlChannel",
        "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel",
        "ssmmessages:OpenDataChannel"
      ]
      Resource = "*"
    }]
  })
}

# --- Shared environment block for both task definitions ---
locals {
  kong_env = [
    { name = "KONG_DATABASE", value = "postgres" },
    { name = "KONG_PG_HOST", value = var.db_host },
    { name = "KONG_PG_PORT", value = tostring(var.db_port) },
    { name = "KONG_PG_DATABASE", value = var.db_name },
    { name = "KONG_PG_USER", value = var.db_username },
    { name = "KONG_PG_SSL", value = "on" },
    { name = "KONG_PG_SSL_VERIFY", value = "off" },
    { name = "KONG_PG_TIMEOUT", value = "5000" },
    { name = "KONG_PG_POOL_SIZE", value = "10" },
    { name = "KONG_PROXY_LISTEN", value = "0.0.0.0:${var.kong_proxy_port}" },
    { name = "KONG_ADMIN_LISTEN", value = "0.0.0.0:${var.kong_admin_port}" },
    { name = "KONG_ADMIN_GUI_LISTEN", value = var.enable_admin_gui ? "0.0.0.0:8002" : "off" },
    { name = "KONG_ADMIN_GUI_URL", value = var.admin_gui_url },
    { name = "KONG_ADMIN_GUI_API_URL", value = var.admin_gui_api_url },
    { name = "KONG_STATUS_LISTEN", value = "0.0.0.0:8100" },
    { name = "KONG_LOG_LEVEL", value = var.kong_log_level },
    { name = "KONG_PROXY_ACCESS_LOG", value = "/dev/stdout" },
    { name = "KONG_ADMIN_ACCESS_LOG", value = "/dev/stdout" },
    { name = "KONG_PROXY_ERROR_LOG", value = "/dev/stderr" },
    { name = "KONG_ADMIN_ERROR_LOG", value = "/dev/stderr" },
    { name = "KONG_PLUGINS", value = "bundled" },
    { name = "KONG_TRUSTED_IPS", value = var.vpc_cidr },
    { name = "KONG_REAL_IP_HEADER", value = "X-Forwarded-For" },
    { name = "KONG_REAL_IP_RECURSIVE", value = "on" },
    { name = "KONG_NGINX_WORKER_PROCESSES", value = "auto" },
    { name = "KONG_UPSTREAM_KEEPALIVE_POOL_SIZE", value = "64" },
    { name = "KONG_UPSTREAM_KEEPALIVE_MAX_REQUESTS", value = "1000" },
    { name = "KONG_UPSTREAM_KEEPALIVE_IDLE_TIMEOUT", value = "60" },
  ]

  kong_secrets = [
    {
      name      = "KONG_PG_PASSWORD"
      valueFrom = "${var.db_credentials_secret_arn}:password::"
    }
  ]
}

# --- Task Definition: Kong Migrations (one-shot) ---
resource "aws_ecs_task_definition" "kong_migrations" {
  family                   = "${var.name_prefix}-migrations"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "kong-migrations"
      image     = var.kong_image
      essential = true
      command   = ["kong", "migrations", "bootstrap"]

      environment = local.kong_env
      secrets     = local.kong_secrets

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.kong_migrations.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "migrations"
        }
      }
    }
  ])

  tags = var.tags
}

# Separate task for running `migrations up` (for upgrades)
resource "aws_ecs_task_definition" "kong_migrations_up" {
  family                   = "${var.name_prefix}-migrations-up"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "kong-migrations-up"
      image     = var.kong_image
      essential = true
      command   = ["kong", "migrations", "up", "--vv"]

      environment = local.kong_env
      secrets     = local.kong_secrets

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.kong_migrations.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "migrations-up"
        }
      }
    }
  ])

  tags = var.tags
}

# --- Task Definition: Kong Gateway (long-running) ---
resource "aws_ecs_task_definition" "kong_gateway" {
  family                   = "${var.name_prefix}-gateway"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "kong-gateway"
      image     = var.kong_image
      essential = true

      portMappings = concat([
        { containerPort = var.kong_proxy_port, protocol = "tcp" },
        { containerPort = var.kong_admin_port, protocol = "tcp" },
        { containerPort = 8100, protocol = "tcp" },
      ], var.enable_admin_gui ? [{ containerPort = 8002, protocol = "tcp" }] : [])

      healthCheck = {
        command     = ["CMD", "kong", "health"]
        interval    = 15
        timeout     = 5
        retries     = 3
        startPeriod = 30
      }

      environment = local.kong_env
      secrets     = local.kong_secrets

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.kong_gateway.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "gateway"
        }
      }

      ulimits = [
        {
          name      = "nofile"
          softLimit = 65536
          hardLimit = 65536
        }
      ]

      stopTimeout = 30
    }
  ])

  tags = var.tags
}

# --- ECS Service: Kong Gateway ---
resource "aws_ecs_service" "kong_gateway" {
  name            = "${var.name_prefix}-gateway-service"
  cluster         = var.cluster_arn
  task_definition = aws_ecs_task_definition.kong_gateway.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  enable_execute_command = var.enable_ecs_exec

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [var.kong_security_group_id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = var.proxy_target_group_arn
    container_name   = "kong-gateway"
    container_port   = var.kong_proxy_port
  }

  load_balancer {
    target_group_arn = var.admin_target_group_arn
    container_name   = "kong-gateway"
    container_port   = var.kong_admin_port
  }

  dynamic "load_balancer" {
    for_each = var.enable_admin_gui && var.gui_target_group_arn != "" ? [1] : []
    content {
      target_group_arn = var.gui_target_group_arn
      container_name   = "kong-gateway"
      container_port   = 8002
    }
  }

  dynamic "load_balancer" {
    for_each = var.enable_admin_gui && var.admin_public_target_group_arn != "" ? [1] : []
    content {
      target_group_arn = var.admin_public_target_group_arn
      container_name   = "kong-gateway"
      container_port   = var.kong_admin_port
    }
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = 60

  lifecycle {
    ignore_changes = [task_definition, desired_count]
  }

  tags = var.tags
}

# --- Auto Scaling ---
resource "aws_appautoscaling_target" "kong" {
  max_capacity       = var.autoscaling_max
  min_capacity       = var.autoscaling_min
  resource_id        = "service/${var.cluster_name}/${aws_ecs_service.kong_gateway.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "kong_cpu" {
  name               = "${var.name_prefix}-kong-cpu-scaling"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.kong.resource_id
  scalable_dimension = aws_appautoscaling_target.kong.scalable_dimension
  service_namespace  = aws_appautoscaling_target.kong.service_namespace

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
    target_value       = 60.0
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
  }
}

resource "aws_appautoscaling_policy" "kong_alb_requests" {
  name               = "${var.name_prefix}-kong-request-scaling"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.kong.resource_id
  scalable_dimension = aws_appautoscaling_target.kong.scalable_dimension
  service_namespace  = aws_appautoscaling_target.kong.service_namespace

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = var.proxy_alb_arn_suffix
    }
    target_value       = 2000.0
    scale_in_cooldown  = 300
    scale_out_cooldown = 60
  }
}

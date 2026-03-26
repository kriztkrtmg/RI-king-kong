# =============================================================================
# RDS PostgreSQL — Kong Datastore
# =============================================================================
# Multi-AZ PostgreSQL instance for Kong DB mode.
# Credentials stored in AWS Secrets Manager (never hardcoded).
# =============================================================================

resource "random_password" "master" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "kong_db" {
  name                    = "${var.name_prefix}/kong-db-credentials"
  recovery_window_in_days = var.environment == "production" ? 30 : 7
  tags                    = var.tags
}

resource "aws_secretsmanager_secret_version" "kong_db" {
  secret_id = aws_secretsmanager_secret.kong_db.id
  secret_string = jsonencode({
    username = var.db_username
    password = random_password.master.result
    host     = aws_db_instance.kong.address
    port     = aws_db_instance.kong.port
    dbname   = var.db_name
  })
}

resource "aws_db_subnet_group" "kong" {
  name       = "${var.name_prefix}-kong-db"
  subnet_ids = var.private_subnet_ids

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-kong-db-subnet-group"
  })
}

resource "aws_db_parameter_group" "kong" {
  name   = "${var.name_prefix}-kong-pg16"
  family = "postgres16"

  parameter {
    name  = "log_connections"
    value = "1"
  }

  parameter {
    name  = "log_disconnections"
    value = "1"
  }

  parameter {
    name  = "log_min_duration_statement"
    value = "1000"
  }

  tags = var.tags
}

resource "aws_db_instance" "kong" {
  identifier = "${var.name_prefix}-kong"

  engine               = "postgres"
  engine_version       = "16.4"
  instance_class       = var.db_instance_class
  allocated_storage    = var.db_allocated_storage
  max_allocated_storage = var.db_max_allocated_storage
  storage_type         = "gp3"
  storage_encrypted    = true

  db_name  = var.db_name
  username = var.db_username
  password = random_password.master.result
  port     = 5432

  db_subnet_group_name   = aws_db_subnet_group.kong.name
  vpc_security_group_ids = [var.db_security_group_id]
  parameter_group_name   = aws_db_parameter_group.kong.name

  multi_az            = var.multi_az
  publicly_accessible = false

  backup_retention_period = var.environment == "production" ? 14 : 3
  backup_window           = "03:00-04:00"
  maintenance_window      = "sun:04:30-sun:05:30"

  deletion_protection       = var.environment == "production"
  skip_final_snapshot       = var.environment != "production"
  final_snapshot_identifier = var.environment == "production" ? "${var.name_prefix}-kong-final" : null
  copy_tags_to_snapshot     = true

  performance_insights_enabled          = true
  performance_insights_retention_period = 7

  enabled_cloudwatch_logs_exports = ["postgresql"]

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-kong-db"
  })
}

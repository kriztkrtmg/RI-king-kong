# --- Derived values and shared infrastructure lookups ---

data "aws_caller_identity" "current" {}

locals {
  name_prefix    = "kong-${var.environment}"
  aws_account_id = data.aws_caller_identity.current.account_id

  tags = {
    Project     = "kong-gateway"
    Environment = var.environment
  }
}

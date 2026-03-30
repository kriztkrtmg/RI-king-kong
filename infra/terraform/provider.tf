provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "kong-gateway"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

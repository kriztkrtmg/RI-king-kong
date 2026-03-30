# Backend is configured per-environment via -backend-config flag:
#   terraform init -backend-config=environments/dev.tfbackend
#
# Example backend config (environments/dev.tfbackend):
#   bucket       = "kong-tfstate-108362741642"
#   key          = "dev/terraform.tfstate"
#   region       = "us-east-1"
#   use_lockfile = true
#   encrypt      = true

terraform {
  backend "s3" {}
}

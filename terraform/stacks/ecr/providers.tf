# -----------------------------------------------------------------------------
# Shared header for every stack (except bootstrap).
# MASTER COPY: stacks/_shared/providers.tf
# Copied into each stack by scripts/sync-shared.sh. Terragrunt's `generate`
# block would do the same job. Don't edit the copies by hand.
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }

  # Partial configuration: bucket, key and region are passed by scripts/tf
  # (-backend-config=...), so the SAME stack code can point at the state of
  # dev, staging or prod. One state bucket per AWS account.
  backend "s3" {
    use_lockfile = true # S3-native locking (Terraform >= 1.10), no DynamoDB table
    encrypt      = true
  }
}

variable "env" {
  description = "Environment name; must exist in modules/registry"
  type        = string
}

module "registry" {
  source = "../../modules/registry"
}

locals {
  me   = module.registry.environments[var.env]
  name = "omnichat-${var.env}"
}

# Credentials come from outside: GitHub OIDC (terraform-plan or terraform-apply
# role) in CI, or an SSO profile locally. allowed_account_ids is the guard
# rail: dev config can never run against prod credentials, or the reverse.
provider "aws" {
  region              = module.registry.primary_region
  allowed_account_ids = [local.me.account_id]

  default_tags {
    tags = {
      env        = var.env
      managed_by = "terraform"
      repo       = "omnichat-infra"
    }
  }
}

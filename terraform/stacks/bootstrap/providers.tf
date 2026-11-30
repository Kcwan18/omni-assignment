# stacks/bootstrap has its OWN header (not the shared one): it creates the
# roles that every other stack runs with, so it can't use them itself.
# Run once per account by an admin (SSO), first with local state:
#   terraform init -backend=false && terraform apply -var-file=../../envs/<env>/env.tfvars
# then move the state into the bucket it created:
#   scripts/tf <env> bootstrap init -migrate-state

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }

  backend "s3" {
    use_lockfile = true
    encrypt      = true
  }
}

variable "env" {
  type = string
}

variable "github_repository" {
  description = "org/repo allowed to assume the CI roles"
  type        = string
  default     = "omnichat/omnichat-infra"
}

module "registry" {
  source = "../../modules/registry"
}

locals {
  me = module.registry.environments[var.env]
}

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

# stacks/database: the app's Postgres. Its own state, because the riskiest
# resource in the repo shouldn't share a plan with frequent app changes.

variable "instance_class" {
  type = string
}

variable "allocated_storage" {
  type    = number
  default = 50
}

variable "multi_az" {
  type = bool
}

variable "backup_retention_days" {
  type = number
}

variable "deletion_protection" {
  type = bool

  # Policy as code, inside Terraform itself: prod can't run without deletion
  # protection, so `plan` fails before anything is changed. With protection
  # on, AWS also refuses any delete or replace of the instance.
  # (Referencing another variable in a validation needs Terraform >= 1.9.)
  validation {
    condition     = var.env != "prod" || var.deletion_protection
    error_message = "deletion_protection must be true in prod."
  }
}

variable "dr_replica" {
  description = "null = no DR replica"
  type = object({
    instance_class       = string
    db_subnet_group_name = optional(string)
  })
  default = null
}

# Always configured; only used when dr_replica != null. Same account, DR region.
provider "aws" {
  alias               = "dr"
  region              = module.registry.dr_region
  allowed_account_ids = [local.me.account_id]

  default_tags {
    tags = {
      env        = var.env
      managed_by = "terraform"
      repo       = "omnichat-infra"
    }
  }
}

data "aws_ssm_parameter" "network" {
  for_each = toset(["vpc_id", "private_subnet_ids"])
  name     = "/omnichat/network/${each.key}"
}

data "aws_ssm_parameter" "db_clients_sg" {
  name = "/omnichat/platform/db_clients_sg"
}

module "postgres" {
  source = "../../modules/rds-postgres"

  providers = {
    aws    = aws
    aws.dr = aws.dr
  }

  identifier                = local.name
  instance_class            = var.instance_class
  allocated_storage         = var.allocated_storage
  multi_az                  = var.multi_az
  backup_retention_days     = var.backup_retention_days
  deletion_protection       = var.deletion_protection
  vpc_id                    = data.aws_ssm_parameter.network["vpc_id"].insecure_value
  subnet_ids                = split(",", data.aws_ssm_parameter.network["private_subnet_ids"].insecure_value)
  client_security_group_ids = [data.aws_ssm_parameter.db_clients_sg.insecure_value]
  dr_replica                = var.dr_replica
}

locals {
  published = {
    endpoint          = module.postgres.endpoint
    port              = tostring(module.postgres.port)
    master_secret_arn = module.postgres.master_secret_arn # the ARN only, never the password
  }
}

resource "aws_ssm_parameter" "published" {
  for_each = local.published

  name  = "/omnichat/database/${each.key}"
  type  = "String"
  value = each.value
}

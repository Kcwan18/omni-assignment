# modules/rds-postgres: Postgres plus an optional cross-region DR replica.
# Differences handled here: size, Multi-AZ, backup retention, deletion
# protection, DR replica. Defaults are the SAFE (prod-like) values, so a
# forgotten variable errs towards safety, not data loss.

terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = ">= 5.0"
      configuration_aliases = [aws.dr]
    }
  }
}

variable "identifier" {
  type = string
}

variable "engine_version" {
  type    = string
  default = "16"
}

variable "instance_class" {
  type = string
}

variable "allocated_storage" {
  description = "GiB at creation"
  type        = number
  default     = 50
}

variable "max_allocated_storage" {
  description = "GiB ceiling for storage autoscaling"
  type        = number
  default     = 500
}

variable "multi_az" {
  type    = bool
  default = true
}

variable "backup_retention_days" {
  type    = number
  default = 14
}

variable "deletion_protection" {
  type    = bool
  default = true
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "client_security_group_ids" {
  description = "Security groups allowed to connect on 5432"
  type        = list(string)
}

variable "dr_replica" {
  description = "null = no DR replica. Otherwise a read replica in the aws.dr region."
  type = object({
    instance_class       = string
    db_subnet_group_name = optional(string) # subnet group in the DR region's VPC
  })
  default = null
}

resource "aws_db_subnet_group" "this" {
  name       = var.identifier
  subnet_ids = var.subnet_ids
}

resource "aws_security_group" "db" {
  name        = "${var.identifier}-db"
  description = "Postgres ${var.identifier}"
  vpc_id      = var.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "clients" {
  for_each = toset(var.client_security_group_ids)

  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = each.value
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
}

resource "aws_db_instance" "primary" {
  identifier     = var.identifier
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name                     = "omnichat"
  username                    = "omnichat_admin"
  manage_master_user_password = true # password lives in Secrets Manager, never in TF state

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.db.id]

  multi_az                  = var.multi_az
  backup_retention_period   = var.backup_retention_days
  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.identifier}-final"
  copy_tags_to_snapshot     = true

  performance_insights_enabled = true
  auto_minor_version_upgrade   = true
  apply_immediately            = false # changes wait for the maintenance window
}

# Cross-region replicas of an encrypted DB need a KMS key in the DR region.
resource "aws_kms_key" "dr" {
  provider = aws.dr
  count    = var.dr_replica == null ? 0 : 1

  description         = "${var.identifier} DR replica"
  enable_key_rotation = true
}

resource "aws_db_instance" "dr" {
  provider = aws.dr
  count    = var.dr_replica == null ? 0 : 1

  identifier          = "${var.identifier}-dr"
  replicate_source_db = aws_db_instance.primary.arn
  instance_class      = var.dr_replica.instance_class

  storage_encrypted    = true
  kms_key_id           = aws_kms_key.dr[0].arn
  db_subnet_group_name = var.dr_replica.db_subnet_group_name

  backup_retention_period = 7 # so a promoted replica has backups from day one
  deletion_protection     = true
  skip_final_snapshot     = true
}

# Note: `lifecycle { prevent_destroy }` cannot take a variable, so it can't
# differ per env. Instead: deletion_protection here, enforced for prod by the
# validation on var.deletion_protection in stacks/database (plan fails if it's off).

output "endpoint" {
  value = aws_db_instance.primary.address
}

output "port" {
  value = aws_db_instance.primary.port
}

output "master_secret_arn" {
  value = aws_db_instance.primary.master_user_secret[0].secret_arn
}

output "security_group_id" {
  value = aws_security_group.db.id
}

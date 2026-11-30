# stacks/service: GENERIC. One state per (env, service):
#   scripts/tf prod     service/omnichat-app    plan
#   scripts/tf internal service/internal-admin  plan
# Adding a service = one tfvars file per env. No new Terraform code.

variable "service_name" {
  type = string
}

variable "image_repository" {
  description = "Repository name in the internal account's ECR"
  type        = string
}

variable "image_tag" {
  description = "Only used when the service is first created. After that CI deploys new images."
  type        = string
  default     = "bootstrap"
}

variable "cpu" {
  type = number
}

variable "memory" {
  type = number
}

variable "desired_count" {
  type = number
}

variable "autoscaling" {
  type = object({
    min        = number
    max        = number
    cpu_target = number
  })
  default = null
}

variable "schedule" {
  type = object({
    scale_down_cron = string
    scale_up_cron   = string
    timezone        = string
  })
  default = null
}

variable "alarm_routing" {
  type = string
}

variable "path_patterns" {
  type = list(string)
}

variable "listener_priority" {
  type = number
}

variable "container_port" {
  type    = number
  default = 8080
}

variable "uses_database" {
  description = "true = attach the db-clients SG and inject DB connection settings"
  type        = bool
  default     = false
}

variable "environment" {
  type    = map(string)
  default = {}
}

data "aws_ssm_parameter" "network" {
  for_each = toset(["vpc_id", "private_subnet_ids"])
  name     = "/omnichat/network/${each.key}"
}

data "aws_ssm_parameter" "platform" {
  for_each = toset([
    "cluster_arn",
    "cluster_name",
    "https_listener_arn",
    "alb_arn_suffix",
    "alb_security_group",
    "db_clients_sg",
    "page_topic_arn",
    "ticket_topic_arn",
  ])
  name = "/omnichat/platform/${each.key}"
}

data "aws_ssm_parameter" "database" {
  for_each = var.uses_database ? toset(["endpoint", "port", "master_secret_arn"]) : toset([])
  name     = "/omnichat/database/${each.key}"
}

locals {
  net = { for k, p in data.aws_ssm_parameter.network : k => p.insecure_value }
  plt = { for k, p in data.aws_ssm_parameter.platform : k => p.insecure_value }
  db  = { for k, p in data.aws_ssm_parameter.database : k => p.insecure_value }

  # The `if var.uses_database` filter gives an empty map when the service has no DB.
  db_environment = {
    for k, v in {
      DB_HOST = lookup(local.db, "endpoint", "")
      DB_PORT = lookup(local.db, "port", "")
      DB_NAME = "omnichat"
    } : k => v if var.uses_database
  }

  # Real life: a dedicated app user per service, not the master user.
  db_secrets = {
    for k, v in {
      DB_USER     = "${lookup(local.db, "master_secret_arn", "")}:username::"
      DB_PASSWORD = "${lookup(local.db, "master_secret_arn", "")}:password::"
    } : k => v if var.uses_database
  }
}

module "service" {
  source = "../../modules/ecs-service"

  name         = "${var.service_name}-${var.env}"
  cluster_arn  = local.plt["cluster_arn"]
  cluster_name = local.plt["cluster_name"]
  vpc_id       = local.net["vpc_id"]
  subnet_ids   = split(",", local.net["private_subnet_ids"])

  extra_security_group_ids = var.uses_database ? [local.plt["db_clients_sg"]] : []

  alb_security_group_id = local.plt["alb_security_group"]
  alb_arn_suffix        = local.plt["alb_arn_suffix"]
  listener_arn          = local.plt["https_listener_arn"]
  listener_priority     = var.listener_priority
  path_patterns         = var.path_patterns

  # Images always come from the internal account's ECR (cross-account pull).
  image          = "${module.registry.hub.account_id}.dkr.ecr.${module.registry.primary_region}.amazonaws.com/${var.image_repository}:${var.image_tag}"
  container_port = var.container_port

  cpu           = var.cpu
  memory        = var.memory
  desired_count = var.desired_count
  autoscaling   = var.autoscaling
  schedule      = var.schedule

  environment = merge({ APP_ENV = var.env }, local.db_environment, var.environment)
  secrets     = local.db_secrets

  alarm_routing = var.alarm_routing
  alarm_topic_arns = {
    page   = local.plt["page_topic_arn"]
    ticket = local.plt["ticket_topic_arn"]
  }
}

output "service_name" {
  value = module.service.service_name
}

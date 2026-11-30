# stacks/platform: the shared runtime of an env: ECS cluster, ALB (+WAF),
# alarm topics, and the "db-clients" security group. Every service sits on top.

variable "domain_name" {
  description = "Domain of the env's ACM certificate, e.g. app.dev.omnichat.example"
  type        = string
}

variable "alb_internal" {
  description = "true = ALB only reachable inside the VPC / peered VPCs"
  type        = bool
  default     = false
}

variable "waf" {
  description = "null = no WAF"
  type = object({
    managed_rule_groups = list(string)
    rate_limit_per_5min = number
  })
  default = null
}

variable "pagerduty_endpoint" {
  description = "PagerDuty SNS integration URL. null = nothing subscribed to the page topic."
  type        = string
  default     = null
  sensitive   = true
}

data "aws_ssm_parameter" "network" {
  for_each = toset(["vpc_id", "public_subnet_ids", "private_subnet_ids"])
  name     = "/omnichat/network/${each.key}"
}

locals {
  vpc_id             = data.aws_ssm_parameter.network["vpc_id"].insecure_value
  public_subnet_ids  = split(",", data.aws_ssm_parameter.network["public_subnet_ids"].insecure_value)
  private_subnet_ids = split(",", data.aws_ssm_parameter.network["private_subnet_ids"].insecure_value)
}

data "aws_acm_certificate" "this" {
  domain      = var.domain_name
  statuses    = ["ISSUED"]
  most_recent = true
}

resource "aws_ecs_cluster" "this" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
  }
}

module "alb" {
  source = "../../modules/alb"

  name            = local.name
  vpc_id          = local.vpc_id
  subnet_ids      = var.alb_internal ? local.private_subnet_ids : local.public_subnet_ids
  internal        = var.alb_internal
  ingress_cidrs   = var.alb_internal ? [local.me.vpc_cidr, module.registry.hub.vpc_cidr] : ["0.0.0.0/0"]
  certificate_arn = data.aws_acm_certificate.this.arn
  waf             = var.waf
}

# Marker group: services that need Postgres attach it; the DB allows it.
# This avoids a DB <-> service dependency cycle between stacks.
resource "aws_security_group" "db_clients" {
  name        = "${local.name}-db-clients"
  description = "Attach to anything that may connect to the env's Postgres"
  vpc_id      = local.vpc_id
}

resource "aws_sns_topic" "page" {
  name = "${local.name}-page"
}

resource "aws_sns_topic" "ticket" {
  name = "${local.name}-ticket" # AWS Chatbot -> Slack channel, set up outside Terraform
}

resource "aws_sns_topic_subscription" "pagerduty" {
  count = nonsensitive(var.pagerduty_endpoint != null) ? 1 : 0

  topic_arn              = aws_sns_topic.page.arn
  protocol               = "https"
  endpoint               = var.pagerduty_endpoint
  endpoint_auto_confirms = true
}

locals {
  published = {
    cluster_arn        = aws_ecs_cluster.this.arn
    cluster_name       = aws_ecs_cluster.this.name
    https_listener_arn = module.alb.https_listener_arn
    alb_arn_suffix     = module.alb.arn_suffix
    alb_security_group = module.alb.security_group_id
    db_clients_sg      = aws_security_group.db_clients.id
    page_topic_arn     = aws_sns_topic.page.arn
    ticket_topic_arn   = aws_sns_topic.ticket.arn
  }
}

resource "aws_ssm_parameter" "published" {
  for_each = local.published

  name  = "/omnichat/platform/${each.key}"
  type  = "String"
  value = each.value
}

# modules/ecs-service: one ECS Fargate service behind the env's shared ALB.
# Differences handled here: task count/size, autoscaling, scale-to-zero at night.

terraform {
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.0" }
  }
}

# ---------------------------------------------------------------- inputs ----

variable "name" {
  description = "e.g. omnichat-app-prod"
  type        = string
}

variable "cluster_arn" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "extra_security_group_ids" {
  description = "e.g. the env's db-clients group, which lets the task reach Postgres"
  type        = list(string)
  default     = []
}

variable "alb_security_group_id" {
  type = string
}

variable "alb_arn_suffix" {
  type = string
}

variable "listener_arn" {
  type = string
}

variable "listener_priority" {
  description = "Unique per service within an env"
  type        = number
}

variable "path_patterns" {
  type = list(string)
}

variable "image" {
  description = "Full image reference incl. tag, e.g. <acct>.dkr.ecr.<region>.amazonaws.com/omnichat-app:1.4.2"
  type        = string
}

variable "container_port" {
  type    = number
  default = 8080
}

variable "health_check_path" {
  type    = string
  default = "/healthz"
}

variable "cpu" {
  type    = number
  default = 512
}

variable "memory" {
  type    = number
  default = 1024
}

variable "desired_count" {
  type    = number
  default = 2
}

variable "autoscaling" {
  description = "null = fixed desired_count"
  type = object({
    min        = number
    max        = number
    cpu_target = number
  })
  default = null
}

variable "schedule" {
  description = "Scale to zero outside working hours. null = always on."
  type = object({
    scale_down_cron = string # e.g. cron(0 21 * * ? *)
    scale_up_cron   = string # e.g. cron(0 8 ? * MON-FRI *)
    timezone        = string # e.g. Asia/Hong_Kong
  })
  default = null
}

variable "environment" {
  description = "Plain env vars for the container"
  type        = map(string)
  default     = {}
}

variable "secrets" {
  description = "Env var name -> Secrets Manager / SSM ARN (injected by ECS at start)"
  type        = map(string)
  default     = {}
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "alarm_routing" {
  description = "page | ticket | none"
  type        = string
}

variable "alarm_topic_arns" {
  type = map(string)
}

# ---------------------------------------------------------------- locals ----

data "aws_region" "current" {}

locals {
  # Scheduling also goes through Application Auto Scaling, so we always
  # register a scalable target; without autoscaling it's pinned min = max.
  scale_min = var.autoscaling == null ? var.desired_count : var.autoscaling.min
  scale_max = var.autoscaling == null ? var.desired_count : var.autoscaling.max

  # ALB target group names max out at 32 characters
  tg_name = substr(var.name, 0, 32)
}

# --------------------------------------------------------------- logging ----

resource "aws_cloudwatch_log_group" "this" {
  name              = "/ecs/${var.name}"
  retention_in_days = var.log_retention_days
}

# ------------------------------------------------------------------- IAM ----

data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# Used by ECS itself: pull the image (cross-account ECR), write logs, read secrets.
resource "aws_iam_role" "execution" {
  name               = "${var.name}-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "read_secrets" {
  statement {
    actions = ["secretsmanager:GetSecretValue"]
    # valueFrom may carry a ":jsonkey::" suffix; the policy needs the bare secret ARN
    resources = length(var.secrets) > 0 ? distinct([for arn in values(var.secrets) : join(":", slice(split(":", arn), 0, 7))]) : ["arn:aws:secretsmanager:*:*:secret:none"]
  }
}

resource "aws_iam_role_policy" "read_secrets" {
  count = length(var.secrets) > 0 ? 1 : 0

  name   = "read-secrets"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.read_secrets.json
}

# Used by the app's own code (S3, SQS, ...). Starts empty: grant per service.
resource "aws_iam_role" "task" {
  name               = "${var.name}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

# ------------------------------------------------------------ networking ----

resource "aws_security_group" "task" {
  name        = "${var.name}-task"
  description = "Tasks of ${var.name}"
  vpc_id      = var.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_vpc_security_group_ingress_rule" "from_alb" {
  security_group_id            = aws_security_group.task.id
  referenced_security_group_id = var.alb_security_group_id
  from_port                    = var.container_port
  to_port                      = var.container_port
  ip_protocol                  = "tcp"
}

resource "aws_lb_target_group" "this" {
  name        = local.tg_name
  port        = var.container_port
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = var.vpc_id

  # Longer than the slowest normal request, so draining tasks finish their
  # in-flight requests during a deploy (see Q4).
  deregistration_delay = 30

  health_check {
    path                = var.health_check_path
    matcher             = "200"
    interval            = 10
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener_rule" "this" {
  listener_arn = var.listener_arn
  priority     = var.listener_priority

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }

  condition {
    path_pattern {
      values = var.path_patterns
    }
  }
}

# --------------------------------------------------------------- service ----

resource "aws_ecs_task_definition" "this" {
  family                   = var.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.cpu)
  memory                   = tostring(var.memory)
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64" # Graviton: cheaper per vCPU
  }

  container_definitions = jsonencode([
    {
      name         = "app"
      image        = var.image
      essential    = true
      stopTimeout  = 30 # time to finish in-flight requests after SIGTERM
      portMappings = [{ containerPort = var.container_port, protocol = "tcp" }]
      environment  = [for k, v in var.environment : { name = k, value = v }]
      secrets      = [for k, v in var.secrets : { name = k, valueFrom = v }]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.this.name
          "awslogs-region"        = data.aws_region.current.name
          "awslogs-stream-prefix" = "app"
        }
      }
    },
  ])
}

resource "aws_ecs_service" "this" {
  name            = var.name
  cluster         = var.cluster_arn
  task_definition = aws_ecs_task_definition.this.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  deployment_minimum_healthy_percent = 100 # never drop below current capacity during a deploy
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = 30
  enable_execute_command             = false
  propagate_tags                     = "SERVICE"

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = var.subnet_ids
    security_groups  = concat([aws_security_group.task.id], var.extra_security_group_ids)
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.this.arn
    container_name   = "app"
    container_port   = var.container_port
  }

  lifecycle {
    # Autoscaling / schedules own the live task count.
    # CI owns the running image (it registers new task definitions on deploy).
    ignore_changes = [desired_count, task_definition]
  }

  depends_on = [aws_lb_listener_rule.this]
}

# ----------------------------------------------------------- autoscaling ----

resource "aws_appautoscaling_target" "this" {
  service_namespace  = "ecs"
  resource_id        = "service/${var.cluster_name}/${aws_ecs_service.this.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = local.scale_min
  max_capacity       = local.scale_max
}

resource "aws_appautoscaling_policy" "cpu" {
  count = var.autoscaling == null ? 0 : 1

  name               = "${var.name}-cpu-target"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.this.service_namespace
  resource_id        = aws_appautoscaling_target.this.resource_id
  scalable_dimension = aws_appautoscaling_target.this.scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = var.autoscaling.cpu_target
    scale_in_cooldown  = 300
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

resource "aws_appautoscaling_scheduled_action" "scale_down" {
  count = var.schedule == null ? 0 : 1

  name               = "${var.name}-night-off"
  service_namespace  = aws_appautoscaling_target.this.service_namespace
  resource_id        = aws_appautoscaling_target.this.resource_id
  scalable_dimension = aws_appautoscaling_target.this.scalable_dimension
  schedule           = var.schedule.scale_down_cron
  timezone           = var.schedule.timezone

  scalable_target_action {
    min_capacity = 0
    max_capacity = 0
  }
}

resource "aws_appautoscaling_scheduled_action" "scale_up" {
  count = var.schedule == null ? 0 : 1

  name               = "${var.name}-morning-on"
  service_namespace  = aws_appautoscaling_target.this.service_namespace
  resource_id        = aws_appautoscaling_target.this.resource_id
  scalable_dimension = aws_appautoscaling_target.this.scalable_dimension
  schedule           = var.schedule.scale_up_cron
  timezone           = var.schedule.timezone

  scalable_target_action {
    min_capacity = local.scale_min
    max_capacity = local.scale_max
  }

  # Two scheduled actions on one target must not be updated concurrently.
  depends_on = [aws_appautoscaling_scheduled_action.scale_down]
}

# ---------------------------------------------------------------- alarms ----

module "alarms" {
  source = "../alarms"

  name                    = var.name
  routing                 = var.alarm_routing
  topic_arns              = var.alarm_topic_arns
  alb_arn_suffix          = var.alb_arn_suffix
  target_group_arn_suffix = aws_lb_target_group.this.arn_suffix
  cluster_name            = var.cluster_name
  service_name            = aws_ecs_service.this.name
}

# --------------------------------------------------------------- outputs ----

output "service_name" {
  value = aws_ecs_service.this.name
}

output "task_role_arn" {
  value = aws_iam_role.task.arn
}

output "security_group_id" {
  value = aws_security_group.task.id
}

output "task_definition_family" {
  value = aws_ecs_task_definition.this.family
}

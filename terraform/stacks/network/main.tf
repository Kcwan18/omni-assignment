# stacks/network: one VPC per env. Applied in all four envs.
# Changes rarely, so it has its own state and an app change can never touch it.

variable "nat_gateway_mode" {
  description = "single | per_az"
  type        = string
}

variable "peer_with_hub" {
  description = "true for spokes (dev/staging/prod); false for internal itself"
  type        = bool
}

# The internal (hub) account, via a narrow role created by stacks/bootstrap.
# Only used when peer_with_hub = true.
provider "aws" {
  alias  = "hub"
  region = module.registry.primary_region

  assume_role {
    role_arn     = "arn:aws:iam::${module.registry.hub.account_id}:role/hub-peering"
    session_name = "network-${var.env}"
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

module "vpc" {
  source = "../../modules/network"

  name             = local.name
  cidr             = local.me.vpc_cidr
  azs              = slice(data.aws_availability_zones.available.names, 0, 3)
  nat_gateway_mode = var.nat_gateway_mode
}

# The hub publishes its VPC ID and route tables to SSM (by this same stack,
# applied in the internal account). insecure_value = plain String parameter.
data "aws_ssm_parameter" "hub_vpc_id" {
  provider = aws.hub
  count    = var.peer_with_hub ? 1 : 0
  name     = "/omnichat/network/vpc_id"
}

data "aws_ssm_parameter" "hub_route_table_ids" {
  provider = aws.hub
  count    = var.peer_with_hub ? 1 : 0
  name     = "/omnichat/network/private_route_table_ids"
}

module "hub_peering" {
  source = "../../modules/hub-peering"
  count  = var.peer_with_hub ? 1 : 0

  providers = {
    aws     = aws
    aws.hub = aws.hub
  }

  name                  = local.name
  spoke_vpc_id          = module.vpc.vpc_id
  spoke_cidr            = local.me.vpc_cidr
  spoke_route_table_ids = module.vpc.private_route_table_ids
  hub_vpc_id            = data.aws_ssm_parameter.hub_vpc_id[0].insecure_value
  hub_cidr              = module.registry.hub.vpc_cidr
  hub_account_id        = module.registry.hub.account_id
  hub_route_table_ids   = split(",", data.aws_ssm_parameter.hub_route_table_ids[0].insecure_value)
}

# Outputs are published as SSM parameters: an explicit contract for the other
# stacks, without giving them read access to this stack's state file.
locals {
  published = {
    vpc_id                  = module.vpc.vpc_id
    vpc_cidr                = module.vpc.vpc_cidr
    public_subnet_ids       = join(",", module.vpc.public_subnet_ids)
    private_subnet_ids      = join(",", module.vpc.private_subnet_ids)
    private_route_table_ids = join(",", module.vpc.private_route_table_ids)
  }
}

resource "aws_ssm_parameter" "published" {
  for_each = local.published

  name  = "/omnichat/network/${each.key}"
  type  = "String"
  value = each.value
}

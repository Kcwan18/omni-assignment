# modules/hub-peering: peers ONE spoke VPC with the internal hub VPC.
# Called from the spoke's network stack, so adding an env never means editing
# the internal env's code. Two providers:
#   aws      -> spoke account (requester side)
#   aws.hub  -> internal account, through a narrow "hub-peering" role that can
#               only accept peering and add routes (see stacks/bootstrap).

terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      version               = ">= 5.0"
      configuration_aliases = [aws.hub]
    }
  }
}

variable "name" {
  type = string
}

variable "spoke_vpc_id" {
  type = string
}

variable "spoke_cidr" {
  type = string
}

variable "spoke_route_table_ids" {
  type = list(string)
}

variable "hub_vpc_id" {
  type = string
}

variable "hub_cidr" {
  type = string
}

variable "hub_account_id" {
  type = string
}

variable "hub_route_table_ids" {
  type = list(string)
}

data "aws_region" "current" {}

resource "aws_vpc_peering_connection" "this" {
  vpc_id        = var.spoke_vpc_id
  peer_vpc_id   = var.hub_vpc_id
  peer_owner_id = var.hub_account_id
  peer_region   = data.aws_region.current.name

  tags = { Name = "${var.name}-to-internal", side = "requester" }
}

resource "aws_vpc_peering_connection_accepter" "hub" {
  provider = aws.hub

  vpc_peering_connection_id = aws_vpc_peering_connection.this.id
  auto_accept               = true

  tags = { Name = "${var.name}-to-internal", side = "accepter" }
}

# count (not for_each): the IDs are unknown until apply, but the list LENGTH is
# known at plan time, which is all count needs.
resource "aws_route" "spoke_to_hub" {
  count = length(var.spoke_route_table_ids)

  route_table_id            = var.spoke_route_table_ids[count.index]
  destination_cidr_block    = var.hub_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.this.id

  depends_on = [aws_vpc_peering_connection_accepter.hub]
}

resource "aws_route" "hub_to_spoke" {
  provider = aws.hub
  count    = length(var.hub_route_table_ids)

  route_table_id            = var.hub_route_table_ids[count.index]
  destination_cidr_block    = var.spoke_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.this.id

  depends_on = [aws_vpc_peering_connection_accepter.hub]
}

# At ~5+ VPCs, or if we need transitive routing: replace this module with a
# Transit Gateway attachment (TGW shared from internal via RAM). Same ownership model.

output "peering_connection_id" {
  value = aws_vpc_peering_connection.this.id
}

# Places every attachment (VPC or VPN) into its segment:
#  - association: the attachment's packets are routed with its segment's table
#  - propagation: the attachment's routes are written into each table in propagate_to
# The rules come from network.yaml and are checked by `netcheck validate` first.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.40, < 6.0"
    }
  }
}

variable "route_table_ids" {
  description = "segment -> TGW route table id"
  type        = map(string)
}

variable "propagate_to" {
  description = "segment -> list of segments whose tables learn its routes"
  type        = map(list(string))
}

variable "attachments" {
  description = "name -> { attachment_id, segment }"
  type = map(object({
    attachment_id = string
    segment       = string
  }))
}

variable "static_routes" {
  description = "Static routes for VPN attachments without BGP: name -> { segment, cidr, attachment }"
  type = map(object({
    segment    = string
    cidr       = string
    attachment = string
  }))
  default = {}
}

locals {
  propagations = merge([
    for name, a in var.attachments : {
      for target in var.propagate_to[a.segment] :
      "${name}:${target}" => { attachment_id = a.attachment_id, table = target }
    }
  ]...)
}

resource "aws_ec2_transit_gateway_route_table_association" "this" {
  for_each                       = var.attachments
  transit_gateway_attachment_id  = each.value.attachment_id
  transit_gateway_route_table_id = var.route_table_ids[each.value.segment]
}

resource "aws_ec2_transit_gateway_route_table_propagation" "this" {
  for_each                       = local.propagations
  transit_gateway_attachment_id  = each.value.attachment_id
  transit_gateway_route_table_id = var.route_table_ids[each.value.table]
}

resource "aws_ec2_transit_gateway_route" "static" {
  for_each                       = var.static_routes
  destination_cidr_block         = each.value.cidr
  transit_gateway_attachment_id  = var.attachments[each.value.attachment].attachment_id
  transit_gateway_route_table_id = var.route_table_ids[each.value.segment]
}

output "propagation_keys" {
  value = keys(local.propagations)
}

# Transit Gateway owned by the network account, one route table per segment,
# shared with the AWS Organization through RAM so workload accounts can attach.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.40, < 6.0"
    }
  }
}

variable "name" {
  type = string
}

variable "amazon_side_asn" {
  type    = number
  default = 64512
}

variable "segments" {
  description = "Segment names; each gets its own TGW route table."
  type        = list(string)
}

variable "organization_arn" {
  description = "AWS Organization ARN to share the TGW with."
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

resource "aws_ec2_transit_gateway" "this" {
  description     = var.name
  amazon_side_asn = var.amazon_side_asn

  # No default table: every attachment must be placed in a segment on purpose.
  default_route_table_association = "disable"
  default_route_table_propagation = "disable"

  # Attachments from accounts in the org are accepted automatically; which
  # segment they land in is still decided here, in the network account.
  auto_accept_shared_attachments = "enable"
  dns_support                    = "enable"
  vpn_ecmp_support               = "enable"

  tags = merge(var.tags, { Name = var.name })
}

resource "aws_ec2_transit_gateway_route_table" "segment" {
  for_each           = toset(var.segments)
  transit_gateway_id = aws_ec2_transit_gateway.this.id
  tags               = merge(var.tags, { Name = "${var.name}-${each.key}", Segment = each.key })
}

resource "aws_ram_resource_share" "tgw" {
  name                      = "${var.name}-tgw"
  allow_external_principals = false
  tags                      = var.tags
}

resource "aws_ram_resource_association" "tgw" {
  resource_arn       = aws_ec2_transit_gateway.this.arn
  resource_share_arn = aws_ram_resource_share.tgw.arn
}

resource "aws_ram_principal_association" "org" {
  principal          = var.organization_arn
  resource_share_arn = aws_ram_resource_share.tgw.arn
}

output "transit_gateway_id" {
  value = aws_ec2_transit_gateway.this.id
}

output "route_table_ids" {
  value = { for k, rt in aws_ec2_transit_gateway_route_table.segment : k => rt.id }
}

output "ram_share_arn" {
  value = aws_ram_resource_share.tgw.arn
}

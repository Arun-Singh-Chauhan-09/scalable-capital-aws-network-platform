# A workload VPC: private subnets in three AZs, small dedicated TGW subnets,
# everything else routed through the Transit Gateway. No IGW, no NAT here:
# a spoke has no direct path to the internet.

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

variable "cidr" {
  type = string
  validation {
    condition     = can(cidrnetmask(var.cidr)) && tonumber(split("/", var.cidr)[1]) >= 16 && tonumber(split("/", var.cidr)[1]) <= 22
    error_message = "cidr must be a valid /16../22 (the module splits it into quarters)."
  }
}

variable "az_ids" {
  description = "AZ IDs (e.g. euc1-az1), stable across accounts unlike AZ names."
  type        = list(string)
  validation {
    condition     = length(var.az_ids) >= 2 && length(var.az_ids) <= 3
    error_message = "Use two or three AZs."
  }
}

variable "transit_gateway_id" {
  type = string
}

variable "tgw_destinations" {
  description = "CIDRs sent to the TGW from private subnets."
  type        = list(string)
  default     = ["10.0.0.0/8", "172.16.0.0/12"]
}

variable "flow_log_retention_days" {
  type    = number
  default = 365
}

variable "tags" {
  type    = map(string)
  default = {}
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  # Quarters 0..2 -> private subnets, quarter 3 -> /+4 TGW subnets.
  private_cidrs = [for i in range(length(var.az_ids)) : cidrsubnet(var.cidr, 2, i)]
  tgw_cidrs     = [for i in range(length(var.az_ids)) : cidrsubnet(cidrsubnet(var.cidr, 2, 3), 4, i)]
  routes = merge([
    for i in range(length(var.az_ids)) : { for d in var.tgw_destinations : "${i}:${d}" => { az = i, cidr = d } }
  ]...)
}

resource "aws_vpc" "this" {
  cidr_block           = var.cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(var.tags, { Name = var.name })
}

# Lock down the default SG so nothing uses it by accident.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(var.tags, { Name = "${var.name}-default-deny" })
}

resource "aws_subnet" "private" {
  count                = length(var.az_ids)
  vpc_id               = aws_vpc.this.id
  cidr_block           = local.private_cidrs[count.index]
  availability_zone_id = var.az_ids[count.index]
  tags                 = merge(var.tags, { Name = "${var.name}-private-${var.az_ids[count.index]}", Tier = "private" })
}

# TGW ENIs live in their own subnets so the TGW gets its own route table
# and NACLs on workload subnets never affect transit traffic.
resource "aws_subnet" "tgw" {
  count                = length(var.az_ids)
  vpc_id               = aws_vpc.this.id
  cidr_block           = local.tgw_cidrs[count.index]
  availability_zone_id = var.az_ids[count.index]
  tags                 = merge(var.tags, { Name = "${var.name}-tgw-${var.az_ids[count.index]}", Tier = "transit" })
}

resource "aws_ec2_transit_gateway_vpc_attachment" "this" {
  transit_gateway_id     = var.transit_gateway_id
  vpc_id                 = aws_vpc.this.id
  subnet_ids             = aws_subnet.tgw[*].id
  dns_support            = "enable"
  appliance_mode_support = "disable"
  tags                   = merge(var.tags, { Name = var.name })
}

# One route table per AZ keeps the door open for per-AZ egress later.
resource "aws_route_table" "private" {
  count  = length(var.az_ids)
  vpc_id = aws_vpc.this.id
  tags   = merge(var.tags, { Name = "${var.name}-private-${var.az_ids[count.index]}" })
}

resource "aws_route_table_association" "private" {
  count          = length(var.az_ids)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

resource "aws_route" "to_tgw" {
  for_each               = local.routes
  route_table_id         = aws_route_table.private[each.value.az].id
  destination_cidr_block = each.value.cidr
  transit_gateway_id     = var.transit_gateway_id
  depends_on             = [aws_ec2_transit_gateway_vpc_attachment.this]
}

# ---- flow logs, encrypted ----------------------------------------------------

data "aws_iam_policy_document" "logs_kms" {
  statement {
    sid       = "AccountAdmin"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }
  statement {
    sid       = "CloudWatchLogs"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/vpc/${var.name}/*"]
    }
  }
}

resource "aws_kms_key" "logs" {
  description         = "${var.name} flow logs"
  enable_key_rotation = true
  policy              = data.aws_iam_policy_document.logs_kms.json
  tags                = var.tags
}

resource "aws_cloudwatch_log_group" "flow" {
  name              = "/vpc/${var.name}/flow-logs"
  retention_in_days = var.flow_log_retention_days
  kms_key_id        = aws_kms_key.logs.arn
  tags              = var.tags
}

data "aws_iam_policy_document" "flow_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "flow" {
  name_prefix        = "flowlogs-"
  assume_role_policy = data.aws_iam_policy_document.flow_assume.json
  tags               = var.tags
}

data "aws_iam_policy_document" "flow_write" {
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["${aws_cloudwatch_log_group.flow.arn}:*"]
  }
}

resource "aws_iam_role_policy" "flow" {
  role   = aws_iam_role.flow.id
  policy = data.aws_iam_policy_document.flow_write.json
}

resource "aws_flow_log" "this" {
  vpc_id                   = aws_vpc.this.id
  traffic_type             = "ALL"
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.flow.arn
  iam_role_arn             = aws_iam_role.flow.arn
  max_aggregation_interval = 60
  tags                     = var.tags
}

output "vpc_id" {
  value = aws_vpc.this.id
}

output "cidr" {
  value = aws_vpc.this.cidr_block
}

output "private_subnet_ids" {
  value = aws_subnet.private[*].id
}

output "private_route_table_ids" {
  value = aws_route_table.private[*].id
}

output "attachment_id" {
  value = aws_ec2_transit_gateway_vpc_attachment.this.id
}

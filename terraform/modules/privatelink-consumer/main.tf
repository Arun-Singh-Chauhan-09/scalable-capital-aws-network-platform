# Consume a partner's PrivateLink endpoint service (e.g. a market-data feed)
# and give it a stable internal name through a private hosted zone.
#
# private_dns_enabled is false on purpose: partners rarely verify a private
# DNS name for every consumer, so we own the name in our own zone.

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

variable "service_name" {
  type = string
}

variable "domain" {
  description = "Name the workloads use, e.g. feed.marketdata.example"
  type        = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "port" {
  type    = number
  default = 443
}

variable "tags" {
  type    = map(string)
  default = {}
}

resource "aws_security_group" "endpoint" {
  name_prefix = "${var.name}-vpce-"
  description = "Interface endpoint for ${var.name}"
  vpc_id      = var.vpc_id
  tags        = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "from_vpc" {
  security_group_id = aws_security_group.endpoint.id
  description       = "Workloads in this VPC"
  ip_protocol       = "tcp"
  from_port         = var.port
  to_port           = var.port
  cidr_ipv4         = var.vpc_cidr
}

resource "aws_vpc_endpoint" "this" {
  vpc_id              = var.vpc_id
  service_name        = var.service_name
  vpc_endpoint_type   = "Interface"
  subnet_ids          = var.subnet_ids
  security_group_ids  = [aws_security_group.endpoint.id]
  private_dns_enabled = false
  tags                = merge(var.tags, { Name = var.name })
}

resource "aws_route53_zone" "partner" {
  name    = var.domain
  comment = "Private name for ${var.name} PrivateLink endpoint"
  tags    = var.tags

  vpc {
    vpc_id = var.vpc_id
  }
}

resource "aws_route53_record" "endpoint" {
  zone_id = aws_route53_zone.partner.zone_id
  name    = var.domain
  type    = "A"

  alias {
    name                   = aws_vpc_endpoint.this.dns_entry[0].dns_name
    zone_id                = aws_vpc_endpoint.this.dns_entry[0].hosted_zone_id
    evaluate_target_health = true
  }
}

output "endpoint_id" {
  value = aws_vpc_endpoint.this.id
}

output "endpoint_state" {
  description = "pendingAcceptance until the partner accepts the connection."
  value       = aws_vpc_endpoint.this.state
}

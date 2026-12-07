# Central DNS in the shared-services VPC (network account):
#  - platform private hosted zone, associated cross-account with every spoke
#  - Route 53 Resolver inbound endpoint (on-prem / partners resolve AWS names)
#  - Resolver outbound endpoint + forwarding rule for the on-prem domain,
#    shared through RAM so spokes in other accounts can associate it
#
# Cross-account PHZ association is two steps: the zone owner creates an
# authorization here, the spoke account creates the association (in the root
# module, with the spoke account's provider). Forget the second step and the
# names simply do not resolve in that VPC: see drills/03.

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

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  description = "At least two subnets in different AZs."
  type        = list(string)
  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "Resolver endpoints need at least two subnets."
  }
}

variable "platform_zone" {
  type = string
}

variable "spoke_vpc_ids" {
  description = "name -> VPC id of spokes in other accounts to authorize on the platform zone"
  type        = map(string)
  default     = {}
}

variable "onprem_domain" {
  type = string
}

variable "onprem_dns_ips" {
  type = list(string)
}

variable "client_cidrs" {
  description = "Who may query the resolver endpoints."
  type        = list(string)
  default     = ["10.0.0.0/8", "172.16.0.0/12"]
}

variable "organization_arn" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

locals {
  dns_rules = merge([
    for c in var.client_cidrs : {
      "tcp:${c}" = { proto = "tcp", cidr = c }
      "udp:${c}" = { proto = "udp", cidr = c }
    }
  ]...)
}

resource "aws_security_group" "resolver" {
  name_prefix = "${var.name}-resolver-"
  description = "Route 53 Resolver endpoints"
  vpc_id      = var.vpc_id
  tags        = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "dns" {
  for_each          = local.dns_rules
  security_group_id = aws_security_group.resolver.id
  description       = "DNS ${each.value.proto} from ${each.value.cidr}"
  ip_protocol       = each.value.proto
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = each.value.cidr
}

resource "aws_vpc_security_group_egress_rule" "dns" {
  for_each          = local.dns_rules
  security_group_id = aws_security_group.resolver.id
  description       = "DNS ${each.value.proto} to ${each.value.cidr}"
  ip_protocol       = each.value.proto
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = each.value.cidr
}

resource "aws_route53_resolver_endpoint" "inbound" {
  name               = "${var.name}-inbound"
  direction          = "INBOUND"
  security_group_ids = [aws_security_group.resolver.id]
  tags               = var.tags

  dynamic "ip_address" {
    for_each = var.subnet_ids
    content {
      subnet_id = ip_address.value
    }
  }
}

resource "aws_route53_resolver_endpoint" "outbound" {
  name               = "${var.name}-outbound"
  direction          = "OUTBOUND"
  security_group_ids = [aws_security_group.resolver.id]
  tags               = var.tags

  dynamic "ip_address" {
    for_each = var.subnet_ids
    content {
      subnet_id = ip_address.value
    }
  }
}

resource "aws_route53_resolver_rule" "onprem" {
  name                 = "${var.name}-forward-${replace(var.onprem_domain, ".", "-")}"
  domain_name          = var.onprem_domain
  rule_type            = "FORWARD"
  resolver_endpoint_id = aws_route53_resolver_endpoint.outbound.id
  tags                 = var.tags

  dynamic "target_ip" {
    for_each = var.onprem_dns_ips
    content {
      ip = target_ip.value
    }
  }
}

resource "aws_route53_resolver_rule_association" "hub" {
  resolver_rule_id = aws_route53_resolver_rule.onprem.id
  vpc_id           = var.vpc_id
}

resource "aws_ram_resource_share" "resolver_rules" {
  name                      = "${var.name}-resolver-rules"
  allow_external_principals = false
  tags                      = var.tags
}

resource "aws_ram_resource_association" "onprem_rule" {
  resource_arn       = aws_route53_resolver_rule.onprem.arn
  resource_share_arn = aws_ram_resource_share.resolver_rules.arn
}

resource "aws_ram_principal_association" "org" {
  principal          = var.organization_arn
  resource_share_arn = aws_ram_resource_share.resolver_rules.arn
}

resource "aws_route53_zone" "platform" {
  name    = var.platform_zone
  comment = "Internal platform names, shared with all spokes"
  tags    = var.tags

  vpc {
    vpc_id = var.vpc_id
  }

  # Spoke associations are managed outside this resource.
  lifecycle {
    ignore_changes = [vpc]
  }
}

resource "aws_route53_vpc_association_authorization" "spoke" {
  for_each = var.spoke_vpc_ids
  zone_id  = aws_route53_zone.platform.zone_id
  vpc_id   = each.value
}

output "platform_zone_id" {
  value = aws_route53_zone.platform.zone_id
}

output "onprem_rule_id" {
  value = aws_route53_resolver_rule.onprem.id
}

output "inbound_resolver_ips" {
  description = "Point on-prem conditional forwarders for the platform zone at these."
  value       = [for ip in aws_route53_resolver_endpoint.inbound.ip_address : ip.ip]
}

output "authorization_ids" {
  value = { for k, a in aws_route53_vpc_association_authorization.spoke : k => a.id }
}

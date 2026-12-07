# Highly available site-to-site VPN to a partner, terminated on the Transit Gateway.
#
# Two customer gateways (two partner routers) x two tunnels each = four tunnels.
# BGP picks the paths, and ECMP on the TGW (vpn_ecmp_support) spreads load
# across the healthy tunnels. AWS maintenance takes one tunnel down at a time,
# so a single tunnel is never "redundant enough".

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

variable "transit_gateway_id" {
  type = string
}

variable "customer_gateway_ips" {
  type = list(string)
  validation {
    condition     = length(var.customer_gateway_ips) >= 2
    error_message = "Use at least two customer gateways for high availability."
  }
}

variable "bgp_asn" {
  type = number
}

variable "tags" {
  type    = map(string)
  default = {}
}

locals {
  cgws = { for i, ip in var.customer_gateway_ips : "cgw${i + 1}" => ip }
}

resource "aws_customer_gateway" "this" {
  for_each   = local.cgws
  bgp_asn    = var.bgp_asn
  ip_address = each.value
  type       = "ipsec.1"
  tags       = merge(var.tags, { Name = "${var.name}-${each.key}" })
}

resource "aws_vpn_connection" "this" {
  for_each            = local.cgws
  customer_gateway_id = aws_customer_gateway.this[each.key].id
  transit_gateway_id  = var.transit_gateway_id
  type                = "ipsec.1"
  static_routes_only  = false

  # Only strong proposals; the partner side must match these.
  tunnel1_ike_versions                 = ["ikev2"]
  tunnel2_ike_versions                 = ["ikev2"]
  tunnel1_phase1_encryption_algorithms = ["AES256-GCM-16"]
  tunnel2_phase1_encryption_algorithms = ["AES256-GCM-16"]
  tunnel1_phase2_encryption_algorithms = ["AES256-GCM-16"]
  tunnel2_phase2_encryption_algorithms = ["AES256-GCM-16"]
  tunnel1_phase1_integrity_algorithms  = ["SHA2-256"]
  tunnel2_phase1_integrity_algorithms  = ["SHA2-256"]
  tunnel1_phase2_integrity_algorithms  = ["SHA2-256"]
  tunnel2_phase2_integrity_algorithms  = ["SHA2-256"]
  tunnel1_phase1_dh_group_numbers      = [20]
  tunnel2_phase1_dh_group_numbers      = [20]
  tunnel1_phase2_dh_group_numbers      = [20]
  tunnel2_phase2_dh_group_numbers      = [20]

  # Keep the tunnel up instead of waiting for the partner to send traffic.
  tunnel1_startup_action = "start"
  tunnel2_startup_action = "start"

  tags = merge(var.tags, { Name = "${var.name}-${each.key}" })
}

output "attachment_ids" {
  description = "cgw key -> TGW attachment id (place these in the partner segment)."
  value       = { for k, v in aws_vpn_connection.this : k => v.transit_gateway_attachment_id }
}

output "vpn_connection_ids" {
  value = { for k, v in aws_vpn_connection.this : k => v.id }
}

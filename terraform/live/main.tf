locals {
  net = yamldecode(file("${path.module}/../../network.yaml"))

  tags = {
    ManagedBy = "terraform"
    Repo      = "scalable-capital-aws-network-platform"
  }

  vpcs_network = { for k, v in local.net.vpcs : k => v if v.account == "network" }
  vpcs_prod    = { for k, v in local.net.vpcs : k => v if v.account == "workload-prod" }
  vpcs_nonprod = { for k, v in local.net.vpcs : k => v if v.account == "workload-nonprod" }

  vpn_partners = { for k, p in local.net.partners : k => p if p.type == "site-to-site-vpn" }
  pl_consumers = { for k, p in local.net.partners : k => p if p.type == "privatelink-consumer" }

  vpc_out = merge(module.vpc_network, module.vpc_prod, module.vpc_nonprod)

  # Keys come from network.yaml, so they are known at plan time.
  vpn_attachments = merge([
    for p, cfg in local.vpn_partners : {
      for i in range(length(cfg.customer_gateways)) :
      "${p}-cgw${i + 1}" => {
        attachment_id = module.vpn[p].attachment_ids["cgw${i + 1}"]
        segment       = cfg.segment
      }
    }
  ]...)

  vpc_attachments = {
    for k, v in local.net.vpcs : k => {
      attachment_id = local.vpc_out[k].attachment_id
      segment       = v.segment
    }
  }
}

# ---- network account: TGW, segments, shared services, partner VPN, DNS -------

module "tgw_hub" {
  source    = "../modules/tgw-hub"
  providers = { aws = aws.network }

  name             = "core-tgw"
  segments         = keys(local.net.segments)
  organization_arn = var.organization_arn
}

module "vpc_network" {
  source    = "../modules/spoke-vpc"
  for_each  = local.vpcs_network
  providers = { aws = aws.network }

  name               = each.key
  cidr               = each.value.cidr
  az_ids             = local.net.az_ids
  transit_gateway_id = module.tgw_hub.transit_gateway_id
}

module "vpn" {
  source    = "../modules/site-to-site-vpn"
  for_each  = local.vpn_partners
  providers = { aws = aws.network }

  name                 = each.key
  transit_gateway_id   = module.tgw_hub.transit_gateway_id
  customer_gateway_ips = each.value.customer_gateways
  bgp_asn              = each.value.bgp_asn
}

module "tgw_segments" {
  source    = "../modules/tgw-segments"
  providers = { aws = aws.network }

  route_table_ids = module.tgw_hub.route_table_ids
  propagate_to    = { for k, s in local.net.segments : k => s.propagate_to }
  attachments     = merge(local.vpc_attachments, local.vpn_attachments)
}

module "dns_hub" {
  source    = "../modules/dns-hub"
  providers = { aws = aws.network }

  name             = "shared-services"
  vpc_id           = module.vpc_network["shared-services"].vpc_id
  subnet_ids       = module.vpc_network["shared-services"].private_subnet_ids
  platform_zone    = local.net.dns.platform_zone
  onprem_domain    = local.net.dns.onprem_forward.domain
  onprem_dns_ips   = local.net.dns.onprem_forward.target_ips
  organization_arn = var.organization_arn

  spoke_vpc_ids = {
    for k, v in local.net.vpcs : k => local.vpc_out[k].vpc_id if v.account != "network"
  }
}

# ---- workload accounts: spokes --------------------------------------------------

module "vpc_prod" {
  source    = "../modules/spoke-vpc"
  for_each  = local.vpcs_prod
  providers = { aws = aws.prod }

  name               = each.key
  cidr               = each.value.cidr
  az_ids             = local.net.az_ids
  transit_gateway_id = module.tgw_hub.transit_gateway_id

  # The TGW must be shared (RAM) before another account can attach to it.
  depends_on = [module.tgw_hub]
}

module "vpc_nonprod" {
  source    = "../modules/spoke-vpc"
  for_each  = local.vpcs_nonprod
  providers = { aws = aws.nonprod }

  name               = each.key
  cidr               = each.value.cidr
  az_ids             = local.net.az_ids
  transit_gateway_id = module.tgw_hub.transit_gateway_id

  depends_on = [module.tgw_hub]
}

# Second half of the cross-account private hosted zone association.
resource "aws_route53_zone_association" "prod" {
  provider   = aws.prod
  for_each   = local.vpcs_prod
  zone_id    = module.dns_hub.platform_zone_id
  vpc_id     = module.vpc_prod[each.key].vpc_id
  depends_on = [module.dns_hub]
}

resource "aws_route53_zone_association" "nonprod" {
  provider   = aws.nonprod
  for_each   = local.vpcs_nonprod
  zone_id    = module.dns_hub.platform_zone_id
  vpc_id     = module.vpc_nonprod[each.key].vpc_id
  depends_on = [module.dns_hub]
}

# Shared (RAM) forwarding rule for the on-prem domain.
resource "aws_route53_resolver_rule_association" "prod" {
  provider         = aws.prod
  for_each         = local.vpcs_prod
  resolver_rule_id = module.dns_hub.onprem_rule_id
  vpc_id           = module.vpc_prod[each.key].vpc_id
}

resource "aws_route53_resolver_rule_association" "nonprod" {
  provider         = aws.nonprod
  for_each         = local.vpcs_nonprod
  resolver_rule_id = module.dns_hub.onprem_rule_id
  vpc_id           = module.vpc_nonprod[each.key].vpc_id
}

# ---- PrivateLink ------------------------------------------------------------------

module "endpoint_service" {
  source    = "../modules/privatelink-provider"
  for_each  = { for k, s in local.net.endpoint_services : k => s if local.net.vpcs[s.vpc].account == "workload-prod" }
  providers = { aws = aws.prod }

  name                = each.key
  vpc_id              = module.vpc_prod[each.value.vpc].vpc_id
  vpc_cidr            = module.vpc_prod[each.value.vpc].cidr
  subnet_ids          = module.vpc_prod[each.value.vpc].private_subnet_ids
  certificate_arn     = var.endpoint_service_certificates[each.key]
  allowed_principals  = lookup(var.endpoint_service_principals, each.key, [])
  acceptance_required = each.value.acceptance_required
}

module "partner_endpoint" {
  source    = "../modules/privatelink-consumer"
  for_each  = { for k, p in local.pl_consumers : k => p if local.net.vpcs[p.consumer_vpc].account == "workload-prod" }
  providers = { aws = aws.prod }

  name         = each.key
  service_name = each.value.service_name
  domain       = each.value.domain
  vpc_id       = module.vpc_prod[each.value.consumer_vpc].vpc_id
  vpc_cidr     = module.vpc_prod[each.value.consumer_vpc].cidr
  subnet_ids   = module.vpc_prod[each.value.consumer_vpc].private_subnet_ids
}

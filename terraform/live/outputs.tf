# `terraform output -json > tf-outputs.json` feeds `python -m netcheck live`.

output "tgw_route_table_ids" {
  value = module.tgw_hub.route_table_ids
}

output "vpc_ids" {
  value = { for k, v in local.vpc_out : k => v.vpc_id }
}

output "endpoint_service_ids" {
  value = { for k, m in module.endpoint_service : k => m.service_id }
}

output "endpoint_service_names" {
  value = { for k, m in module.endpoint_service : k => m.service_name }
}

output "vpn_connection_ids" {
  value = merge([
    for p, m in module.vpn : { for cgw, id in m.vpn_connection_ids : "${p}-${cgw}" => id }
  ]...)
}

output "inbound_resolver_ips" {
  value = module.dns_hub.inbound_resolver_ips
}

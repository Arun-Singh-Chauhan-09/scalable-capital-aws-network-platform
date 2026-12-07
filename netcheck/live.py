"""Read-only checks against a deployed network (boto3 EC2 client).

Functions take a client so they can be tested with a fake; boto3 is only
imported by the CLI when you actually run `netcheck live`.
"""

from __future__ import annotations

import ipaddress

from . import Finding, error, warning
from .model import Network


def _pages(client, method: str, key: str, **kwargs):
    token = None
    while True:
        args = dict(kwargs)
        if token:
            args["NextToken"] = token
        resp = getattr(client, method)(**args)
        yield from resp.get(key, [])
        token = resp.get("NextToken")
        if not token:
            return


def tgw_routes(ec2, net: Network, table_ids: dict[str, str]) -> list[Finding]:
    """Compare each segment's TGW route table with network.yaml.

    table_ids: segment name -> TGW route table id (Terraform output `tgw_route_table_ids`).
    Flags blackhole routes and routes that point into a segment the policy denies.
    """
    findings: list[Finding] = []
    denied: dict[str, set[str]] = {}
    for a, b in net.deny:
        denied.setdefault(a, set()).add(b)
        denied.setdefault(b, set()).add(a)

    for segment, rt_id in table_ids.items():
        resp = ec2.search_transit_gateway_routes(
            TransitGatewayRouteTableId=rt_id,
            Filters=[{"Name": "state", "Values": ["active", "blackhole"]}],
        )
        for route in resp.get("Routes", []):
            prefix = route.get("DestinationCidrBlock")
            if route.get("State") == "blackhole":
                findings.append(error(
                    "tgw-blackhole",
                    f"{segment} table {rt_id}: {prefix} is a blackhole "
                    f"(attachment deleted or static blackhole); traffic is dropped silently",
                ))
                continue
            if not prefix:
                continue
            p = ipaddress.ip_network(prefix)
            for other in denied.get(segment, ()):
                sup = net.segments[other].supernet if other in net.segments else None
                if sup and p.subnet_of(ipaddress.ip_network(sup)):
                    findings.append(error(
                        "tgw-policy-drift",
                        f"{segment} table {rt_id} has a route to {prefix} in denied segment {other}",
                    ))
        if resp.get("AdditionalRoutesAvailable"):
            findings.append(warning("tgw-truncated", f"{segment} table {rt_id}: more routes than one page"))
    return findings


def endpoint_connections(ec2, service_ids: list[str]) -> list[Finding]:
    """Flag endpoint connections to our endpoint services that need a decision."""
    findings: list[Finding] = []
    if not service_ids:
        return findings
    for conn in _pages(
        ec2,
        "describe_vpc_endpoint_connections",
        "VpcEndpointConnections",
        Filters=[{"Name": "service-id", "Values": service_ids}],
    ):
        state = conn.get("VpcEndpointState", "").lower()
        who = f"{conn.get('VpcEndpointId')} from account {conn.get('VpcEndpointOwner')}"
        if state == "pendingacceptance":
            findings.append(warning(
                "privatelink-pending",
                f"{who} on {conn.get('ServiceId')} is waiting for acceptance; "
                f"verify the account is the expected partner before accepting",
            ))
        elif state in ("failed", "rejected", "expired"):
            findings.append(error("privatelink-failed", f"{who} on {conn.get('ServiceId')} is {state}"))
    return findings


def vpn_tunnels(ec2, vpn_ids: list[str]) -> list[Finding]:
    """Each VPN connection has two tunnels; flag any that are DOWN."""
    findings: list[Finding] = []
    if not vpn_ids:
        return findings
    resp = ec2.describe_vpn_connections(VpnConnectionIds=vpn_ids)
    for vpn in resp.get("VpnConnections", []):
        tunnels = vpn.get("VgwTelemetry", [])
        down = [t for t in tunnels if t.get("Status") != "UP"]
        if tunnels and len(down) == len(tunnels):
            findings.append(error("vpn-down", f"{vpn['VpnConnectionId']}: all tunnels down"))
        for t in down:
            if len(down) < len(tunnels):
                findings.append(warning(
                    "vpn-tunnel-down",
                    f"{vpn['VpnConnectionId']} tunnel {t.get('OutsideIpAddress')} is "
                    f"{t.get('Status')}: running without redundancy ({t.get('StatusMessage', '')})",
                ))
    return findings

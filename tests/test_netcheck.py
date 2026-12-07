import copy
import socket
from pathlib import Path

import pytest
import yaml

from netcheck import cidr, dnscheck, live, reach
from netcheck.__main__ import main
from netcheck.model import from_dict

ROOT = Path(__file__).resolve().parents[1]
RAW = yaml.safe_load((ROOT / "network.yaml").read_text())


@pytest.fixture
def raw():
    return copy.deepcopy(RAW)


def checks(raw_dict):
    net = from_dict(raw_dict)
    return {f.check for f in cidr.check(net) + reach.check(net) if f.level == "error"}


# --- the committed design is clean -------------------------------------------

def test_repo_network_yaml_is_clean():
    assert main(["validate", str(ROOT / "network.yaml")]) == 0


def test_matrix_matches_intent():
    m = reach.matrix(from_dict(RAW))
    assert m[("prod", "shared")] == "yes"
    assert m[("nonprod", "shared")] == "yes"
    assert m[("prod", "partner")] == "yes"
    assert m[("prod", "nonprod")] == "no"
    assert m[("partner", "shared")] == "no"
    assert m[("partner", "nonprod")] == "no"


# --- address plan -------------------------------------------------------------

def test_overlapping_vpc_is_caught(raw):
    raw["vpcs"]["risk-prod"] = {"account": "workload-prod", "segment": "prod", "cidr": "10.16.16.0/20"}
    assert "cidr-overlap" in checks(raw)


def test_partner_overlapping_vpc_is_caught(raw):
    raw["partners"]["exchange-gateway"]["cidrs"] = ["10.16.0.0/24"]
    assert "cidr-overlap" in checks(raw)


def test_vpc_in_wrong_segment_range(raw):
    raw["vpcs"]["payments-nonprod"]["cidr"] = "10.17.0.0/20"  # inside prod's /12
    assert "cidr-wrong-segment" in checks(raw)


def test_vpc_too_small_for_module(raw):
    raw["vpcs"]["payments-prod"]["cidr"] = "10.16.0.0/24"
    assert "cidr-size" in checks(raw)


def test_invalid_cidr_host_bits(raw):
    raw["vpcs"]["payments-prod"]["cidr"] = "10.16.0.1/20"
    assert "cidr-invalid" in checks(raw)


# --- segmentation -------------------------------------------------------------

def test_policy_violation_when_prod_and_nonprod_exchange_routes(raw):
    raw["segments"]["prod"]["propagate_to"].append("nonprod")
    raw["segments"]["nonprod"]["propagate_to"].append("prod")
    assert "policy-violation" in checks(raw)


def test_half_route_is_caught(raw):
    # partner keeps its route into prod, but prod stops propagating into partner:
    # prod -> partner packets leave, replies have no route back.
    raw["segments"]["prod"]["propagate_to"].remove("partner")
    found = checks(raw)
    assert "half-route" in found


def test_unknown_segment(raw):
    raw["segments"]["prod"]["propagate_to"].append("prd")
    assert "unknown-segment" in checks(raw)


# --- dns ----------------------------------------------------------------------

def test_dns_ok():
    f = dnscheck.check({"api.internal": ["10.16.0.0/12"]}, resolve=lambda n: ["10.16.3.4"])
    assert f == []


def test_dns_public_answer_is_flagged():
    f = dnscheck.check({"feed.marketdata.example": ["10.16.16.0/20"]}, resolve=lambda n: ["52.28.1.1"])
    assert [x.check for x in f] == ["dns-public-answer"]


def test_dns_nxdomain_is_flagged():
    def nx(name):
        raise socket.gaierror(-2, "Name or service not known")

    f = dnscheck.check({"payments.internal.scalable.example": ["10.16.0.0/20"]}, resolve=nx)
    assert [x.check for x in f] == ["dns-unresolvable"]


def test_dns_wrong_private_range():
    f = dnscheck.check({"x.internal": ["10.16.0.0/20"]}, resolve=lambda n: ["10.32.0.9"])
    assert [x.check for x in f] == ["dns-unexpected-range"]


# --- live checks with a fake EC2 client ---------------------------------------

class FakeEC2:
    def __init__(self, routes=None, connections=None, vpns=None):
        self.routes = routes or {}
        self.connections = connections or []
        self.vpns = vpns or []

    def search_transit_gateway_routes(self, TransitGatewayRouteTableId, Filters):
        return {"Routes": self.routes.get(TransitGatewayRouteTableId, [])}

    def describe_vpc_endpoint_connections(self, Filters, NextToken=None):
        return {"VpcEndpointConnections": self.connections}

    def describe_vpn_connections(self, VpnConnectionIds):
        return {"VpnConnections": self.vpns}


def test_live_blackhole_and_drift():
    ec2 = FakeEC2(routes={"tgw-rtb-prod": [
        {"DestinationCidrBlock": "10.16.0.0/20", "State": "active"},
        {"DestinationCidrBlock": "10.32.0.0/20", "State": "active"},   # nonprod leaked into prod
        {"DestinationCidrBlock": "10.16.16.0/20", "State": "blackhole"},
    ]})
    f = live.tgw_routes(ec2, from_dict(RAW), {"prod": "tgw-rtb-prod"})
    assert sorted(x.check for x in f) == ["tgw-blackhole", "tgw-policy-drift"]


def test_live_pending_privatelink():
    ec2 = FakeEC2(connections=[
        {"VpcEndpointId": "vpce-1", "VpcEndpointOwner": "111111111111",
         "ServiceId": "vpce-svc-1", "VpcEndpointState": "pendingAcceptance"},
        {"VpcEndpointId": "vpce-2", "VpcEndpointOwner": "222222222222",
         "ServiceId": "vpce-svc-1", "VpcEndpointState": "available"},
    ])
    f = live.endpoint_connections(ec2, ["vpce-svc-1"])
    assert [x.check for x in f] == ["privatelink-pending"]


def test_live_vpn_one_tunnel_down_is_warning_both_down_is_error():
    one = FakeEC2(vpns=[{"VpnConnectionId": "vpn-a", "VgwTelemetry": [
        {"OutsideIpAddress": "1.1.1.1", "Status": "UP"},
        {"OutsideIpAddress": "2.2.2.2", "Status": "DOWN", "StatusMessage": "IPSEC IS DOWN"}]}])
    both = FakeEC2(vpns=[{"VpnConnectionId": "vpn-b", "VgwTelemetry": [
        {"OutsideIpAddress": "1.1.1.1", "Status": "DOWN"},
        {"OutsideIpAddress": "2.2.2.2", "Status": "DOWN"}]}])
    assert [(x.level, x.check) for x in live.vpn_tunnels(one, ["vpn-a"])] == [("warning", "vpn-tunnel-down")]
    assert [(x.level, x.check) for x in live.vpn_tunnels(both, ["vpn-b"])] == [("error", "vpn-down")]

"""Address-plan checks: valid CIDRs, no overlaps, VPCs inside their segment's range."""

from __future__ import annotations

import ipaddress
from itertools import combinations

from . import Finding, error
from .model import Network

# The spoke-vpc module splits a VPC into quarters and carves /28-or-larger TGW
# subnets out of the last quarter, so the VPC must be between /16 and /22.
MIN_PREFIX, MAX_PREFIX = 16, 22


def _net(cidr: str):
    return ipaddress.ip_network(cidr, strict=True)


def check(net: Network) -> list[Finding]:
    findings: list[Finding] = []
    ranges: list[tuple[str, ipaddress.IPv4Network]] = []

    try:
        org = _net(net.org_supernet)
    except ValueError as exc:
        return [error("cidr-invalid", f"organization supernet: {exc}")]

    for seg in net.segments.values():
        if seg.supernet:
            try:
                s = _net(seg.supernet)
            except ValueError as exc:
                findings.append(error("cidr-invalid", f"segment {seg.name}: {exc}"))
                continue
            if not s.subnet_of(org):
                findings.append(error("cidr-outside-org", f"segment {seg.name} {s} is outside {org}"))

    for vpc in net.vpcs.values():
        try:
            n = _net(vpc.cidr)
        except ValueError as exc:
            findings.append(error("cidr-invalid", f"vpc {vpc.name}: {exc}"))
            continue
        if not MIN_PREFIX <= n.prefixlen <= MAX_PREFIX:
            findings.append(error(
                "cidr-size",
                f"vpc {vpc.name} is /{n.prefixlen}; must be /{MIN_PREFIX}../{MAX_PREFIX}",
            ))
        if not n.subnet_of(org):
            findings.append(error("cidr-outside-org", f"vpc {vpc.name} {n} is outside {org}"))
        seg = net.segments.get(vpc.segment)
        if seg is None:
            findings.append(error("unknown-segment", f"vpc {vpc.name} uses unknown segment {vpc.segment!r}"))
        elif seg.supernet and not n.subnet_of(_net(seg.supernet)):
            findings.append(error(
                "cidr-wrong-segment",
                f"vpc {vpc.name} {n} is outside its segment {seg.name} range {seg.supernet}",
            ))
        ranges.append((f"vpc {vpc.name}", n))

    for p in net.partners.values():
        for c in p.cidrs:
            try:
                ranges.append((f"partner {p.name}", _net(c)))
            except ValueError as exc:
                findings.append(error("cidr-invalid", f"partner {p.name}: {exc}"))

    for (a_name, a), (b_name, b) in combinations(ranges, 2):
        if a.overlaps(b):
            findings.append(error("cidr-overlap", f"{a_name} {a} overlaps {b_name} {b}"))

    return findings

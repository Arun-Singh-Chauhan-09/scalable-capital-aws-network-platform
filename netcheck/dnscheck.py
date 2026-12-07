"""Check that internal names resolve to private IPs inside the expected ranges.

Run it from inside a VPC (a bastion, an ECS task, a Lambda in the VPC). The
classic failure it catches: a VPC that is not associated with a private hosted
zone, so the name either fails (NXDOMAIN) or quietly resolves to a public record
and traffic leaves through the internet instead of PrivateLink.
"""

from __future__ import annotations

import ipaddress
import socket
from collections.abc import Callable, Iterable

from . import Finding, error

Resolver = Callable[[str], list[str]]


def system_resolver(name: str) -> list[str]:
    infos = socket.getaddrinfo(name, None, family=socket.AF_INET, type=socket.SOCK_STREAM)
    return sorted({info[4][0] for info in infos})


def check(expectations: dict[str, Iterable[str]], resolve: Resolver = system_resolver) -> list[Finding]:
    """expectations: hostname -> CIDRs its addresses must fall in."""
    findings: list[Finding] = []
    for name, cidrs in expectations.items():
        allowed = [ipaddress.ip_network(c) for c in cidrs]
        try:
            addrs = resolve(name)
        except (socket.gaierror, OSError) as exc:
            findings.append(error(
                "dns-unresolvable",
                f"{name} does not resolve ({exc}); is this VPC associated with the private hosted zone?",
            ))
            continue
        if not addrs:
            findings.append(error("dns-unresolvable", f"{name} returned no addresses"))
            continue
        for a in addrs:
            ip = ipaddress.ip_address(a)
            if not ip.is_private:
                findings.append(error(
                    "dns-public-answer",
                    f"{name} -> {a} is public: traffic would leave through the internet, not PrivateLink",
                ))
            elif not any(ip in n for n in allowed):
                findings.append(error(
                    "dns-unexpected-range",
                    f"{name} -> {a} is outside {', '.join(map(str, allowed))}",
                ))
    return findings

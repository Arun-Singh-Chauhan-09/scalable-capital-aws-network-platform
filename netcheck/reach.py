"""Model Transit Gateway segmentation and check it against the deny policy.

A TGW route table belongs to one segment. An attachment is *associated* with its
segment's table (that table decides where its packets go) and *propagates* its
routes into every table listed in `propagate_to`.

Traffic from A to B needs B's routes in A's table (forward path) and A's routes
in B's table (return path). If only one exists, the TCP handshake leaves and the
reply is dropped: a "half route", which looks like a timeout, not a refusal.
"""

from __future__ import annotations

from . import Finding, error, warning
from .model import Network


def route_table(net: Network, segment: str) -> set[str]:
    """Segments whose routes end up in `segment`'s TGW route table."""
    return {s.name for s in net.segments.values() if segment in s.propagate_to}


def forward(net: Network, a: str, b: str) -> bool:
    return b in route_table(net, a)


def can_reach(net: Network, a: str, b: str) -> bool:
    return forward(net, a, b) and forward(net, b, a)


def matrix(net: Network) -> dict[tuple[str, str], str]:
    """(a, b) -> 'yes' | 'half' | 'no'."""
    out = {}
    names = sorted(net.segments)
    for a in names:
        for b in names:
            if can_reach(net, a, b):
                out[(a, b)] = "yes"
            elif forward(net, a, b) or forward(net, b, a):
                out[(a, b)] = "half"
            else:
                out[(a, b)] = "no"
    return out


def check(net: Network) -> list[Finding]:
    findings: list[Finding] = []
    names = set(net.segments)

    for seg in net.segments.values():
        for target in seg.propagate_to:
            if target not in names:
                findings.append(error("unknown-segment", f"{seg.name} propagates to unknown segment {target!r}"))

    for a, b in net.deny:
        for name in (a, b):
            if name not in names:
                findings.append(error("unknown-segment", f"deny policy names unknown segment {name!r}"))
        if a in names and b in names:
            if can_reach(net, a, b):
                findings.append(error("policy-violation", f"{a} and {b} can reach each other"))
            elif forward(net, a, b) or forward(net, b, a):
                findings.append(warning(
                    "policy-half-route",
                    f"{a} and {b} have a one-way route; not reachable, but remove it",
                ))

    denied = {frozenset(p) for p in net.deny}
    checked = set()
    for a in sorted(names):
        for b in sorted(names):
            pair = frozenset((a, b))
            if a == b or pair in denied or pair in checked:
                continue
            checked.add(pair)
            if forward(net, a, b) != forward(net, b, a):
                src, dst = (a, b) if forward(net, a, b) else (b, a)
                findings.append(error(
                    "half-route",
                    f"{src} has a route to {dst} but {dst} has no route back to {src}: "
                    f"connections will time out. Fix: add {dst} to segments.{src}.propagate_to, "
                    f"or remove {src} from segments.{dst}.propagate_to",
                ))

    return findings

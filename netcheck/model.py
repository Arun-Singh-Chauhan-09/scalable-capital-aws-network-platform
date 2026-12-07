"""Load network.yaml into plain data structures."""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

import yaml


@dataclass
class Segment:
    name: str
    propagate_to: list[str]
    supernet: str | None = None


@dataclass
class Vpc:
    name: str
    account: str
    segment: str
    cidr: str


@dataclass
class Partner:
    name: str
    type: str
    segment: str | None = None
    cidrs: list[str] = field(default_factory=list)


@dataclass
class Network:
    org_supernet: str
    segments: dict[str, Segment]
    deny: list[tuple[str, str]]
    vpcs: dict[str, Vpc]
    partners: dict[str, Partner]


def from_dict(raw: dict) -> Network:
    segments = {
        name: Segment(name, list(s.get("propagate_to", [])), s.get("supernet"))
        for name, s in (raw.get("segments") or {}).items()
    }
    vpcs = {
        name: Vpc(name, v["account"], v["segment"], v["cidr"])
        for name, v in (raw.get("vpcs") or {}).items()
    }
    partners = {
        name: Partner(name, p["type"], p.get("segment"), list(p.get("cidrs", [])))
        for name, p in (raw.get("partners") or {}).items()
    }
    deny = [tuple(pair) for pair in (raw.get("policy") or {}).get("deny", [])]
    return Network(raw["organization"]["supernet"], segments, deny, vpcs, partners)


def load(path: str | Path) -> Network:
    with open(path, encoding="utf-8") as fh:
        return from_dict(yaml.safe_load(fh))

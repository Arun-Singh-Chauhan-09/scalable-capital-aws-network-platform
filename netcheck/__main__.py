"""CLI.

  python -m netcheck validate network.yaml      # CIDR plan + segmentation policy (runs in CI)
  python -m netcheck matrix network.yaml        # who can reach whom
  python -m netcheck dns name=cidr[,cidr] ...   # run inside a VPC
  python -m netcheck live network.yaml --outputs tf-outputs.json   # read-only AWS checks
"""

from __future__ import annotations

import argparse
import json
import sys

from . import cidr, dnscheck, reach
from .model import load


def _report(findings) -> int:
    for f in findings:
        print(f)
    errors = [f for f in findings if f.level == "error"]
    print(f"{len(errors)} error(s), {len(findings) - len(errors)} warning(s)")
    return 1 if errors else 0


def cmd_validate(args) -> int:
    net = load(args.file)
    return _report(cidr.check(net) + reach.check(net))


def cmd_matrix(args) -> int:
    net = load(args.file)
    m = reach.matrix(net)
    names = sorted(net.segments)
    width = max(len(n) for n in names + ["from \\ to"]) + 2
    print("from \\ to".ljust(width) + "".join(n.ljust(width) for n in names))
    for a in names:
        print(a.ljust(width) + "".join(m[(a, b)].ljust(width) for b in names))
    return 0


def cmd_dns(args) -> int:
    expectations = {}
    for item in args.expect:
        name, _, cidrs = item.partition("=")
        expectations[name] = cidrs.split(",") if cidrs else ["10.0.0.0/8"]
    return _report(dnscheck.check(expectations))


def cmd_live(args) -> int:
    import boto3  # only needed here

    from . import live

    net = load(args.file)
    with open(args.outputs, encoding="utf-8") as fh:
        out = {k: v["value"] for k, v in json.load(fh).items()}
    ec2 = boto3.client("ec2", region_name=args.region)
    findings = live.tgw_routes(ec2, net, out.get("tgw_route_table_ids", {}))
    findings += live.endpoint_connections(ec2, list(out.get("endpoint_service_ids", {}).values()))
    findings += live.vpn_tunnels(ec2, list(out.get("vpn_connection_ids", {}).values()))
    return _report(findings)


def main(argv=None) -> int:
    p = argparse.ArgumentParser(prog="netcheck")
    sub = p.add_subparsers(dest="cmd", required=True)
    v = sub.add_parser("validate")
    v.add_argument("file")
    v.set_defaults(fn=cmd_validate)
    m = sub.add_parser("matrix")
    m.add_argument("file")
    m.set_defaults(fn=cmd_matrix)
    d = sub.add_parser("dns")
    d.add_argument("expect", nargs="+", help="hostname=cidr[,cidr]")
    d.set_defaults(fn=cmd_dns)
    lv = sub.add_parser("live")
    lv.add_argument("file")
    lv.add_argument("--outputs", required=True, help="terraform output -json > tf-outputs.json")
    lv.add_argument("--region", default="eu-central-1")
    lv.set_defaults(fn=cmd_live)
    args = p.parse_args(argv)
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())

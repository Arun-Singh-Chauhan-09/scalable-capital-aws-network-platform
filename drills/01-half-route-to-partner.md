# Drill 01: the VPN is up, but connections to the partner time out

## Break it

A refactor removes `partner` from `segments.prod.propagate_to` in `network.yaml`.
It looks harmless: the partner segment still propagates into prod, so prod's
TGW route table still has `172.20.0.0/24 -> VPN`.

## What it looks like in AWS

- Both VPN connections show tunnels **UP**, BGP sessions are established.
- From a prod task: `nc -vz 172.20.0.10 443` hangs, then times out. No "connection refused".
- Prod VPC flow logs: outbound `ACCEPT` to 172.20.0.10:443, no return traffic.
- `aws ec2 search-transit-gateway-routes` on the **partner** route table returns
  no route to 10.16.0.0/20.

The SYN leaves through the prod table and reaches the partner. The SYN-ACK comes
back on the VPN attachment, which is associated with the *partner* table, and that
table has no route to prod. The TGW drops it without saying anything.

The lesson: on a TGW, reachability needs two routes, one in each direction's
table. A working tunnel tells you nothing about the return path.

## Catch it before it ships

`netcheck validate` models association and propagation per segment and fails CI:

```
$ python -m netcheck validate network.yaml
[ERROR] half-route: prod has a route to partner but partner has no route back to prod: connections will time out. Fix: add partner to segments.prod.propagate_to, or remove prod from segments.partner.propagate_to
1 error(s), 0 warning(s)
```

## Fix

Put `partner` back in `segments.prod.propagate_to`. `terraform plan` shows one new
`aws_ec2_transit_gateway_route_table_propagation` per prod VPC attachment.

## What I saw on AWS

TODO: run against a deployed sandbox and paste the flow log lines and route search output.

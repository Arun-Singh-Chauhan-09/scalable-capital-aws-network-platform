# Drill 02: overlapping CIDR, and prod leaking into non-prod

Both are mistakes in a pull request to `network.yaml`, so both should fail in
CI, before any plan reaches AWS.

## 2a. A new VPC reuses a range

A team copies the `brokerage-prod` block for a new `risk-prod` VPC and forgets
to change the CIDR.

```
$ python -m netcheck validate network.yaml
[ERROR] cidr-overlap: vpc brokerage-prod 10.16.16.0/20 overlaps vpc risk-prod 10.16.16.0/20
1 error(s), 0 warning(s)
```

Why it matters: overlapping VPCs cannot both be reached through the same TGW
route table, and re-addressing a VPC later means rebuilding everything in it.
The same check covers partner ranges from VPNs, because a partner that uses
10.x space can collide with us. (PrivateLink partners are the exception: they
get an ENI in our VPC, so their own CIDRs never meet ours.)

## 2b. Someone "temporarily" connects prod and non-prod

To debug something, prod and nonprod are added to each other's `propagate_to`.

```
$ python -m netcheck validate network.yaml
[ERROR] policy-violation: prod and nonprod can reach each other
1 error(s), 0 warning(s)
```

The deny list in `network.yaml` is the written-down rule, and the check makes it
enforceable in review instead of tribal knowledge. For a regulated platform this is also audit
evidence: the rule, the check and the CI history show the separation held.

## Drift after deploy

If someone changes routes by hand in the console, `netcheck live` reads the real
TGW route tables and reports any route that points into a denied segment:

```
[ERROR] tgw-policy-drift: prod table tgw-rtb-... has a route to 10.32.0.0/20 in denied segment nonprod
```

(This output is from the unit test with a fake EC2 client; see `tests/`.)

# Drill 03: a new spoke can't resolve internal names

## Break it

Add a VPC in the non-prod account but skip the `aws_route53_zone_association`
for it (or apply only the network account's state, which creates the
authorization but not the association).

Cross-account private hosted zone association is two steps:

1. the zone owner (network account) creates `aws_route53_vpc_association_authorization`
2. the VPC owner (workload account) creates `aws_route53_zone_association`

Step 1 on its own changes nothing.

## What it looks like

From a task in the new VPC:

```
$ python -m netcheck dns payments.internal.scalable.example=10.16.0.0/20
[ERROR] dns-unresolvable: payments.internal.scalable.example does not resolve ([Errno -2] Name or service not known); is this VPC associated with the private hosted zone?
1 error(s), 0 warning(s)
```

(Captured outside AWS, where the zone does not exist; inside an unassociated
VPC the result is the same NXDOMAIN.)

The worse version: a name that *also* exists in public DNS. With no private zone
association the VPC resolver returns the public answer, the app connects to a
public IP, and traffic leaves through the internet (or fails at the egress
firewall). `dnscheck` flags that as `dns-public-answer`.

## Fix

Apply the workload account's association. In this repo both halves live in
`terraform/live/main.tf`, so one apply creates both.

## What I saw on AWS

TODO: deploy two accounts, skip the association, paste `dig` output from inside the VPC.

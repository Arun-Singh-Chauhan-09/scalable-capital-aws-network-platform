# Drill 04: a partner can't connect over PrivateLink, and a VPN tunnel goes down

## 4a. Endpoint stuck in pendingAcceptance

`payments-api` is exposed with `acceptance_required = true`. A partner creates an
interface endpoint for our service name; on their side it shows
`pendingAcceptance` and connections time out.

That is by design: every new consumer is a decision, because a principal on the
allow list can be wider than one partner (a whole account). `netcheck live` lists
waiting connections with the account that asked:

```
[WARNING] privatelink-pending: vpce-1 from account 111111111111 on vpce-svc-1 is waiting for acceptance; verify the account is the expected partner before accepting
```

Fix: confirm the account id with the partner through a known channel, then
`aws ec2 accept-vpc-endpoint-connections --service-id ... --vpc-endpoint-ids ...`.

Other things that break PrivateLink and are worth checking in this order:
1. The partner's endpoint has no subnet in an AZ where our NLB has a node. Use AZ IDs on both sides.
2. The NLB target (our ALB) is unhealthy, so the NLB has nowhere to send traffic.
3. The ALB security group doesn't allow the NLB's private IPs. This repo allows the VPC CIDR for that reason.

## 4b. One of four VPN tunnels is down

AWS maintenance or a partner router restart takes one tunnel down. Traffic keeps
flowing over the others (BGP + ECMP), so nobody notices until the second one fails.

```
[WARNING] vpn-tunnel-down: vpn-a tunnel 2.2.2.2 is DOWN: running without redundancy (IPSEC IS DOWN)
[ERROR] vpn-down: vpn-b: all tunnels down
```

(Outputs from the unit tests with a fake EC2 client.)

One tunnel down is a warning and a ticket. All tunnels on a connection down is an
error and a page. In production the same rule goes into CloudWatch: an alarm on
`TunnelState` per tunnel, plus a composite alarm when every tunnel to a partner is down.

## What I saw on AWS

TODO: deploy the endpoint service in one account and a consumer in another, paste the states.

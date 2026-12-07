# scalable-capital-aws-network-platform

> Personal proof-of-work project by Arun Singh Chauhan, written for an application
> to the Cloud Site Reliability Engineer (Network) role at Scalable Capital.
> Not affiliated with, endorsed by, or based on any internal information of
> Scalable Capital. All account ids, names and ranges are examples.

A multi-account AWS network for a regulated fintech platform, written in Terraform
and Python:

- **Transit Gateway hub** in a network account, shared through RAM, with one route
  table per **segment** (`shared`, `prod`, `nonprod`, `partner`). Prod and non-prod
  can never reach each other.
- **Spoke VPCs** in workload accounts: private subnets over three AZ IDs, dedicated
  TGW subnets, no internet path, encrypted flow logs.
- **Partner connectivity, two ways:**
  - **Site-to-site VPN** on the TGW: two customer gateways, four tunnels, BGP and ECMP, IKEv2 only.
  - **PrivateLink**, in both directions. We expose `payments-api` to partners
    (NLB → internal ALB, acceptance required) and consume a partner's market-data
    feed through an interface endpoint with our own private DNS name.
- **Route 53**: a platform private hosted zone associated cross-account, Resolver
  inbound/outbound endpoints, and an on-prem forwarding rule shared through RAM.
- **`netcheck`** (Python): validates the address plan and segmentation in CI
  before Terraform runs, and checks the deployed network afterwards.
- **Drills**: four break/fix stories in `drills/`.

## Design in one picture

```
                         network account
                 ┌───────────────────────────────────┐
  partner ══VPN══╪═▶ Transit Gateway (no default RT) │
  (4 tunnels,    │    RT shared ◀─ shared-services VPC (Resolver in/out, platform PHZ)
   BGP)          │    RT prod   │    RT nonprod  │  RT partner
                 └──────┬───────┴────────┬───────┴───────────┘
                        │ RAM share      │
       workload-prod    │                │     workload-nonprod
   ┌────────────────────┴──┐       ┌─────┴──────────────┐
   │ payments-prod VPC      │       │ payments-nonprod   │
   │  NLB → ALB → service   │◀─PrivateLink── partner accounts
   │ brokerage-prod VPC     │       └────────────────────┘
   │  vpce → market-data ───┼──PrivateLink──▶ vendor
   └────────────────────────┘
```

Who can reach whom (from `python -m netcheck matrix network.yaml`):

```
from \ to  nonprod    partner    prod       shared
nonprod    yes        no         no         yes
partner    no         no         yes        no
prod       no         yes        yes        yes
shared     yes        no         yes        yes
```

## One file drives everything

`network.yaml` holds the accounts, VPC CIDRs, segments, the deny policy, partners
and DNS. Terraform reads it with `yamldecode`, and `netcheck validate` checks it on
every pull request. A change to the network is a reviewable diff to one file, and
it is checked before any plan is run.

`netcheck validate` fails on:

| check | catches |
|---|---|
| `cidr-overlap` | two VPCs, or a VPC and a VPN partner, sharing address space |
| `cidr-wrong-segment` | a non-prod VPC carved out of the prod range |
| `cidr-size` | VPCs the spoke module can't split (must be /16 to /22) |
| `policy-violation` | segments on the deny list that can reach each other |
| `half-route` | a route in one direction only: the tunnel is up but connections time out |

`netcheck live` (read-only, boto3) checks the deployed network: blackhole TGW routes,
routes that drifted into a denied segment, PrivateLink connections waiting for
acceptance, and VPN connections running on fewer tunnels than they should.

`netcheck dns` runs inside a VPC and fails if an internal name doesn't resolve or
resolves to a public IP.

## Decisions worth discussing

- **Segments, not peering.** VPC peering doesn't scale past a handful of VPCs and
  isn't transitive. A TGW with one route table per segment makes isolation a
  property of routing, which is easier to audit than security groups alone.
- **No default TGW route table.** With default association off, every attachment
  is placed in a segment on purpose, in the network account. A new account can
  attach, but it can't choose its own segment.
- **AZ IDs, not AZ names.** `eu-central-1a` can be a different data centre in each
  account. PrivateLink and cross-account designs need the same physical AZs.
- **NLB in front of ALB for PrivateLink.** Endpoint services only front NLBs. The
  ALB keeps TLS policy, header checks and L7 routing.
- **PrivateLink rather than VPN for SaaS partners.** There's no routing between
  networks, overlapping CIDRs don't matter, and each consumer is explicitly accepted.
  VPN stays for partners with their own data centres and routers.
- **`private_dns_enabled = false` on consumed endpoints.** We own the name in our
  own private zone instead of depending on the vendor's DNS setup.
- **Four tunnels per VPN partner.** AWS maintenance takes tunnels down one at a
  time. One tunnel down is a warning; all tunnels down is a page.

## Layout

```
network.yaml                    source of truth
netcheck/                       Python: model, cidr, reach, dnscheck, live, CLI
tests/                          pytest (17 tests, fake EC2 client for live checks)
terraform/modules/
  tgw-hub/                      TGW, per-segment route tables, RAM share
  tgw-segments/                 associations + propagations from network.yaml
  spoke-vpc/                    VPC, subnets, TGW attachment, flow logs (KMS)
  site-to-site-vpn/             2 CGWs x 2 tunnels, BGP, IKEv2
  privatelink-provider/         NLB -> ALB -> endpoint service, allowed principals
  privatelink-consumer/         interface endpoint + private hosted zone alias
  dns-hub/                      Resolver endpoints, forwarding rule, platform PHZ
terraform/live/                 one root, three account providers (assume role)
drills/                         break/fix stories
```

## Run it

```bash
pip install -r requirements-dev.txt
make check          # ruff, pytest, netcheck validate, terraform validate
make matrix

# deploy (needs an AWS Organization and three accounts)
cd terraform/live
cp backend.hcl.example backend.hcl && cp terraform.tfvars.example terraform.tfvars
terraform init -backend-config=backend.hcl
terraform plan
terraform output -json > ../../tf-outputs.json
cd ../.. && python -m netcheck live network.yaml --outputs tf-outputs.json
```

## What is tested, and what isn't

- **Tested:** `netcheck` has 17 unit tests covering the CIDR plan, segmentation,
  half routes, DNS checks, and live checks against a fake EC2 client. They run in
  CI together with `terraform fmt`, `terraform validate` on every module, and tflint.
  Checkov runs in report-only mode.
- **Not tested yet:** I haven't applied this to real AWS accounts. A three-account
  TGW with VPN and Resolver endpoints costs real money per hour. The "What I saw on
  AWS" sections in the drills are still TODO.
- **Next steps:** centralised egress (NAT + Network Firewall in an inspection VPC
  with appliance mode), IPAM pools instead of hand-written CIDRs, CloudWatch alarms
  for `TunnelState`, and Fargate/Lambda workloads behind the ALB.

# 01 — network: global VPC, Cloud NAT, Private Google Access, PSC

## The structural difference from AWS

| | AWS | GCP |
|---|---|---|
| VPC scope | regional | **global** |
| subnets | tied to one AZ | tied to one **region** |
| cross-AZ traffic | billed $0.01/GB each way | free within a zone-pair? **no** — within a region, free between zones; **across regions, billed as egress** |
| NAT | a gateway per AZ | a Cloud Router feature, per region, with reserved IPs |
| reaching Google APIs | VPC endpoints (gateway free, interface paid) | **Private Google Access** (free) or Private Service Connect |
| firewall | stateful SG + stateless NACL | stateful hierarchical firewall policies |

The consequence: a VM in `europe-west1` can reach a subnet in `europe-west4` with **no peering,
no route table, no TGW attachment** — and that traffic appears on the bill as
`Network Egress Europe-West4`. "It's one VPC so it's free" is a common and expensive belief.

## Cloud NAT is not a gateway

```
Cloud Router (regional)
   └── Cloud NAT (regional)
         ├── applies to: LIST_OF_SUBNETWORKS (you choose)
         └── nat_ips: reserved addresses, or auto-allocated (changes on rebuild)
```

Three facts that matter operationally:

1. **NAT is per region.** A subnet in a second region needs its own NAT, or its instances have
   no egress. This is the GCP equivalent of the per-AZ NAT problem, at region granularity.
2. **`nat_ip_allocate_option`**: `AUTO_ONLY` is cheaper and gives you an IP that changes. If a
   partner allowlists you, use `MANUAL_ONLY` with reserved addresses — that is why this module
   creates two.
3. **NAT has a connection limit** (~64k per IP, and ports per VM per destination are capped).
   At high request rates to a single destination, the symptom is intermittent timeouts with no
   error, and adding a NAT IP is the fix.

## Private Google Access: the free egress saving

Enabled per subnet (the module does it by default). With it, a VM with **no external IP** can
reach `*.googleapis.com` — Artifact Registry, GCS, BigQuery, Cloud Logging — over Google's
network, not through NAT and not over the internet.

What it does **not** cover: anything that is not a Google API. A `pip install` from PyPI still
needs NAT. That distinction is the difference between a cluster that pulls its images fine and
one that cannot install a package at 2am.

## Private Service Connect, when PGA is not enough

PSC publishes a service behind a private IP inside your VPC. Two uses:

| Use | Why |
|---|---|
| consume a Google API over a private endpoint with your own IP | data residency and a fixed IP for a firewall rule |
| consume a partner/SaaS service | no VPC peering, no CIDR overlap, one-way |
| expose *your* service to another VPC | the GCP replacement for cross-project peering for a single service |

The trade against VPC peering: peering is bidirectional and transitive-by-attachment; PSC is
one-directional and per-service. For 3+ VPCs, PSC or a Network Connectivity Center hub beats
the n(n−1)/2 peering mesh.

## Shared VPC: when the network team owns the network

```
host project (prj-network)      service projects (prj-prod-app, prj-prod-data)
  VPC + subnets + firewall  ←──  VMs, GKE clusters, Cloud SQL private IP
  IAM: roles/compute.networkAdmin to the network team
  service project admins get roles/compute.networkUser on specific subnets only
```

That last line is the whole value: a service project admin can create a VM in the subnet you
gave them and **cannot** create a subnet, change a firewall rule, or peer the VPC.

When not to: a single team, a single environment. Shared VPC adds a cross-project dependency to
every apply, and the failure mode (`PERMISSION_DENIED` on `compute.subnetworks.use`) is a
30-minute hunt through two projects' IAM.

## Firewall: hierarchical policies change the model

| Layer | Scope | Evaluated |
|---|---|---|
| VPC firewall rules | one VPC | after the org/folder policies |
| **hierarchical firewall policies** | org / folder | **before**, and can have `goto_next` |

A folder-level policy with a `goto_next` action is how you get "no ingress from the internet
anywhere in prod, regardless of what the project does" — the thing an AWS SCP cannot express,
because security groups are not policy-controlled.

GCP's implied rules matter here: **egress to 0.0.0.0/0 is allowed by default**, and ingress is
denied. So a VPC is "private" because instances have no external IP, not because of a firewall
rule. The module adds an explicit deny-all-ingress rule with a `Sid`-worthy name purely so the
flow logs and the review have something to point at.

## The verification commands that answer "why can't it reach X"

```bash
# what does this VM actually have?
gcloud compute instances describe <vm> --zone <z> \
  --format='value(networkInterfaces[0].accessConfigs,networkInterfaces[0].networkIP)'

# is Private Google Access on for the subnet?
gcloud compute networks subnets describe <subnet> --region <r> \
  --format='value(privateIpGoogleAccess)'

# is NAT actually translating? (the log is the only truth)
gcloud logging read 'resource.type="nat_gateway"' --limit 20 \
  --format='value(jsonPayload.allocation_status,jsonPayload.connection)'

# firewall: which rules apply to this instance, in order
gcloud compute firewall-rules list --format='table(name,direction,priority,sourceRanges.list())' \
  --filter='network:<vpc>'
```

# 09 — Colocation and self-hosting: two sites, one platform

Splitting workloads between a colocation rack and your own space is not a hardware
question — it is a **failure-domain and operations** question. This document covers
the topology, what belongs where, and how to run two independent clusters without
pretending they are one.

## The core rule

**Never stretch a Proxmox cluster across a WAN.**

Corosync is a synchronous consensus protocol and `pmxcfs` writes are synchronous
too: every global write waits for a quorum round trip. A 3 ms link with jitter does
not "mostly work" — it produces API timeouts during quiet hours and a split-brain
the first time the tunnel flaps. `docs/01-cluster-design.md#corosync-links` has the
latency table; the short version is: same-rack, ideally under 1 ms.

So: **two clusters, two PBS instances, one operational model.**

```
┌──────────── site A: colocation ─────────────┐   ┌────── site B: self-hosted ──────┐
│  pve1  pve2  pve3        pbs-a              │   │  pve-lab          pbs-b          │
│  cluster A (quorum 2/3)  primary backups    │   │  cluster B (or single node)      │
│                          ↓ sync (limited)   │──▶│  replica of A's backups          │
└──────────────┬──────────────────────────────┘   └──────────────┬──────────────────┘
               │                                                 │
               └──────────── WireGuard, management + sync ────────┘
                     qdevice (third site, optional): 1 vote for A
```

## What belongs where

Assign by the workload's *requirements*, not by which box has free RAM:

| Workload trait | Best site | Reason |
|---|---|---|
| Must be reachable from the internet, low latency users | colocation | upstream bandwidth, BGP/static transit, real firewall |
| Needs 3 nodes + shared storage (Ceph) | colocation | the cluster needs its peers in the same failure domain |
| Runs the only copy of production data | colocation, with sync to B | primary where the network is, replica where you can reach it |
| Dev/test, CI runners, lab experiments | self-hosted | noisy, rebooted often, worth nothing if lost |
| The offsite PBS replica | self-hosted | a backup in the same building as the original is not offsite |
| Monitoring that must survive site A | self-hosted (or third site) | you want to see the outage, not be part of it |
| Jump host / VPN concentrator | either, but not both | one way in, audited |
| Anything with physical access requirements (GPUs, tape, lab hardware) | self-hosted | obvious, but people forget it when placing VMs |

Two rules that prevent most cross-site confusion:

- **One workload, one home.** A guest that "kind of runs in both" has two configs
  and no owner.
- **Do not put the arbiter in either site.** A QDevice for cluster A belongs at a
  third location (a small VPS is enough); otherwise a site outage removes the vote
  that was supposed to break the tie.

## Addressing, DNS and time across sites

| Concern | Rule | Why |
|---|---|---|
| Subnets | site A `10.40.0.0/16`, site B `10.50.0.0/16` — **never overlapping** | overlapping ranges make routing a guess; NAT does not fix DNS, logs or reverse lookups |
| DNS | internal zone with both sites, split-horizon if needed | hostnames must resolve identically from both sides |
| NTP | each site syncs locally (stratum-2 in each), not across the tunnel | corosync and Ceph both break on drift, and the tunnel adds jitter |
| Certificate names | `pve1.lab.internal` etc., never IPs | ACME renewal and cookie/ticket checks depend on the name |
| Time zones | irrelevant for the platform, useful for humans — set guest TZ by policy | log correlation |

If both sites must share an internal name space, use a real internal zone (or a
WireGuard-routed `10.x` plan) rather than hosts-file patches. The first time a
guest fails over, `/etc/hosts` on three nodes is the thing you forgot.

## The link between sites

One WireGuard tunnel, two purposes, and nothing else:

| Traffic | Allowed | Notes |
|---|---|---|
| SSH / PVE API to the **other** site | yes, from the jump host only | convenience for operations |
| Prometheus `remote_write` / scraping the other site | yes | one dashboard for both |
| PBS sync (A → B) | yes, scheduled, `--rate` limited | the reason the link exists |
| Corosync, Ceph, live migration | **no** | see the core rule above |
| Guest application traffic | no, unless it is an explicit service | keep product traffic off the management tunnel |

Practical tunnel settings (full design in [`../wireguard/`](../wireguard)):

- MTU **1420** inside the tunnel, 1500 outside; set it on the `wg0` interface and
  let guests inherit.
- `PersistentKeepalive = 25` on the side behind NAT (site B), never both.
- One `/30` or `/29` per tunnel for the endpoint addresses, plus routed site
  prefixes — a tunnel that only routes its own two addresses cannot reach a PBS on
  the far side.
- `wg show` first, then `ping -M do -s 1392` to prove MTU, then the service.

## Backup flow across sites

The point of the second site is the **offsite copy**, not a second primary:

```
pve guests ──vzdump──▶ PBS-A (site A) ──sync, 30 min, rate-limited──▶ PBS-B (site B)
                                    └── nightly verify on both
```

| Decision | Setting | Reason |
|---|---|---|
| sync direction | A → B only, one-way | a two-way sync turns an operator error into two copies of the mistake |
| frequency | every 30 min | PBS syncs completed snapshots; your RPO is bounded by the *PVE* backup schedule, not the sync |
| bandwidth | limit to leave headroom for management | the tunnel carries SSH and monitoring too |
| `--remove-vanished` | `false` | keeps B's copies if A loses a datastore |
| retention on B | at least as long as A | B is the copy you restore from when A is gone |
| encryption | required if B is physically less controlled | B holds full guest images |

Rehearse the scenario: **A is gone, restore from B.** Quarterly, with the clock
running. That drill is the whole point of the second site; everything else is
convenience.

## Access model with two sites

| Path | Design |
|---|---|
| Human access | one jump host (WireGuard endpoint) → SSH/PVE API. No direct 8006 from the internet on either site |
| Automation | API tokens scoped to pools (`docs/06-access-and-security.md`), one token per site |
| Emergency access | out-of-band (BMC/IPMI) on a separate VLAN, reachable only through the jump host; credentials in the offline store |
| Remote hands | written procedure: what they may touch (power cycle, cable, disk swap), what they may not (login, reconfigure), and how they confirm identity |
| Break-glass | a documented sequence to reach the jump host if the tunnel is down (provider console, BMC, or a physical visit) |

Remote hands without a procedure is how a "please reboot pve2" becomes a wiped
node. Write it as a checklist with exact slot/NIC identifiers, and keep it in
`runbooks/` so it is versioned, not in someone's inbox.

## Operating two clusters without pretending they are one

| Concern | Approach |
|---|---|
| Inventory | both clusters described in one place (this repo's `infrastructure-as-code/`, or a per-site `ansible` inventory) |
| Guest placement | explicit: production guests have a documented home site and a documented recovery site |
| Monitoring | one Prometheus scraping both (via tunnel), separate alert labels per site; the *self-hosted* monitoring sees site A die |
| Backups | every guest lists its PBS + replica, and its restore test date |
| Changes | never change both sites in the same window; site B first if it is the canary, site A first if it is the one you can reach |
| Documentation | per-site README: addresses, credentials location (not the credentials), who to call |

## What not to do

| Anti-pattern | Why it fails |
|---|---|
| Stretch cluster A across the tunnel | corosync + pmxcfs need sub-2 ms; a flap costs more than the hardware you saved |
| Two-way PBS sync | an accidental delete propagates both directions |
| Same subnets at both sites | routing, DNS and log correlation all break; NAT hides it until it does not |
| The arbiter inside a site | the site outage takes the tie-break with it |
| "It replicates, so it is a backup" | `pvesr` copies corruption and deletions within seconds |
| Guests floating between sites | no owner, no capacity plan, two inconsistent configs |
| No remote-hands procedure | physical intervention becomes improvisation on your only production rack |

## Migration path (self-hosted → colo, later)

1. Stand up the colo cluster as a *new* cluster; do not move nodes into it.
2. Restore guests from PBS into the new cluster, one at a time, and cut DNS.
3. Keep the old site as the PBS replica for at least one full retention cycle.
4. Decommission the old cluster only after a restore from the *new* site has been
   tested and a drill restored a guest from the colo PBS.

That order means every step is reversible without relying on the thing you are
replacing.

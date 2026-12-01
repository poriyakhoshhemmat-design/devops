# 02 — Network design

Everything the cluster does — quorum, live migration, Ceph replication, backup,
console access — is a network flow with its own requirements. One flat bridge for
all of it is how you get a cluster that "randomly" slows down during backups.

## Physical topology

```
                        ┌──────────────────────────────┐
                        │   upstream / colo transit    │
                        │   /29 public, BGP or static  │
                        └──────────────┬───────────────┘
                                       │
                              ┌────────┴────────┐
                              │  L3 firewall    │  OPNsense / MikroTik / your
                              │  (routing+NAT)  │  switch's L3 core
                              └────────┬────────┘
                                       │ 802.1Q trunk, all VLANs
                    ┌──────────────────┴───────────────────┐
                    │        ToR-1 (MLAG peer)             │
                    │  25G ports, VLAN trunk, LACP         │
                    └──────┬────────┬─────────┬────────────┘
                           │        │         │
                    ═════════════════════════════════  MLAG / vPC pair
                           │        │         │
                    ┌──────┴────────┴─────────┴────────────┐
                    │        ToR-2 (MLAG peer)             │
                    └──────────────────┬───────────────────┘
                                       │
              ┌────────────────────────┴────────────────────────┐
              │                    each PVE node                 │
              │  eno1 ─┐                    eno3 ─┐              │
              │  eno2 ─┴─ bond0 (25G, 1500)  eno4 ─┴─ bond1 (25G, 9000)
              │         vmbr0 VLAN-aware          vmbr1 storage/ceph
              └─────────────────────────────────────────────────┘
```

Two bonds per node, each with one leg on each ToR. That gives four independent
failure modes covered at once: NIC, cable, SFP and switch — while a single bond
would only cover the first three.

## VLAN plan

| VLAN | Name | Subnet | MTU | Purpose | Routed by |
|---|---|---|---|---|---|
| 10 | `mgmt` | 10.40.10.0/24 | 1500 | PVE UI/API/SSH, corosync **ring0**, DNS/NTP | L3 firewall |
| 20 | `corosync` | 10.40.20.0/24 | 1500 | optional dedicated ring, low jitter | not routed |
| 30 | `ceph-public` | 10.40.30.0/24 | 9000 | MON/MGR clients, RBD access from nodes | not routed |
| 31 | `ceph-cluster` | 10.40.31.0/24 | 9000 | OSD↔OSD replication and backfill | not routed |
| 40 | `storage` | 10.40.40.0/24 | 9000 | NFS/iSCSI if you add a NAS, PBS target | L3 firewall |
| 50 | `vm-prod` | 10.40.50.0/24 | 1500 | production guest traffic | L3 firewall |
| 51 | `vm-staging` | 10.40.51.0/24 | 1500 | staging guests | L3 firewall |
| 60 | `dmz` | 10.40.60.0/24 | 1500 | guests reachable from the internet | L3 firewall (strict ACL) |
| 70 | `backup` | 10.40.70.0/24 | 1500 | PBS traffic, colo↔home sync endpoints | L3 firewall |
| 80 | `oob` | 10.40.80.0/24 | 1500 | IPMI/BMC, switch management, PDU | jump host only |
| 90 | `guest-lan` | 10.40.90.0/24 | 1500 | untrusted devices, no route to anything else | L3 firewall |

Rules that keep this sane:

- **Never route 20/30/31.** Corosync and Ceph are cluster-internal L2 domains. A
  router between them adds latency and a security surface for no benefit.
- **One VLAN per failure domain.** Wiping `vm-prod` during a firewall change must
  not touch `mgmt`.
- **OOB is separate hardware.** IPMI on the production VLAN means a compromised
  hypervisor owns the BMC too. VLAN 80 terminates on a jump host, nothing else.

## Bonds

```bash
# /etc/network/interfaces (excerpt, full file in config/network/interfaces)
auto bond0
iface bond0 inet manual
        bond-slaves eno1 eno2
        bond-mode 802.3ad          # LACP
        bond-miimon 100
        bond-lacp-rate fast        # 1s, so a link failure converges quickly
        bond-xmit-hash-policy layer3+4
        mtu 1500

auto bond1
iface bond1 inet manual
        bond-slaves eno3 eno4
        bond-mode 802.3ad
        bond-miimon 100
        bond-lacp-rate fast
        bond-xmit-hash-policy layer3+4
        mtu 9000                   # storage/ceph only
```

| Setting | Why this value |
|---|---|
| `802.3ad` (LACP) | switch-assisted load balance + link failure detection; `balance-rr` breaks with MLAG, `active-backup` wastes a link |
| `layer3+4` hash | spreads flows by IP **and** port; `layer2` puts every flow to one host on one link |
| `lacp-rate fast` | failover in ~1 s instead of 30 s; corosync notices a dead ring quickly |
| `miimon 100` | 100 ms link polling |
| separate MTU per bond | an MTU mismatch on one leg silently blackholes 9k frames |

LACP does **not** make one TCP flow faster than one link. Ceph and PBS both use
many parallel flows, which is exactly why they benefit.

## Bridges: why two, not one

A Linux bridge is one L2 domain, and **MTU is an L2 property**. A single
VLAN-aware bridge carrying both 1500-byte VM VLANs and 9000-byte Ceph VLANs would
force 9000 everywhere — including to every guest NIC, guest OS, and any device
that must talk to it. So:

| Bridge | Uplink | MTU | Carries | Notes |
|---|---|---|---|---|
| `vmbr0` | bond0 | 1500 | VLANs 10, 50, 51, 60, 70, 90 (trunk, `bridge-vids 2-4094`) | `bridge-vlan-aware yes`; guests get tagged taps automatically |
| `vmbr1` | bond1 | 9000 | VLANs 30, 31 (Ceph), 40 (storage) | no VLAN-aware needed if only the node itself uses it; add it if you want jumbo guest storage networks |

```bash
auto vmbr0
iface vmbr0 inet static
        address 10.40.10.11/24
        gateway 10.40.10.1
        bridge-ports bond0
        bridge-stp off
        bridge-fd 0
        bridge-vlan-aware yes
        bridge-vids 2-4094
        mtu 1500

auto vmbr1
iface vmbr1 inet static
        address 10.40.30.11/24
        bridge-ports bond1
        bridge-stp off
        bridge-fd 0
        mtu 9000

# corosync ring1 rides a VLAN on the storage bond: separate switch path,
# but stays 1500 so it never depends on jumbo support.
auto vmbr1.20
iface vmbr1.20 inet static
        address 10.40.20.11/24
        mtu 1500
```

MTU consistency is not optional: `ping -M do -s 8972 10.40.30.12` from every node
to every other node. If that fragments or fails, Ceph will look "slow and
random" for weeks.

## SDN: when a VLAN bridge is not enough

Proxmox SDN (`pve-network`) adds zones, vnets and an IPAM on top of the same
bridges. Use it when tenants or teams need self-service networks, not to replace
the base VLANs above.

| Zone type | Use it for | MTU note |
|---|---|---|
| `vlan` | expose a VLAN far away from the host's L2 — lets a guest VLAN exist on a bond that does not trunk it | same as underlay (9000 ok) |
| `simple` | isolated L2 within one node, no uplink (test labs) | any |
| `vxlan` | L2 between nodes/sites over L3 | outer 1500 → inner **1450**; set `mtu 1450` on the zone |
| `evpn` | multi-site L2 with BGP control plane, anycast gateway | same 1450 inner; needs FRR + L3 underlay |

```bash
# what the configs in config/sdn/ produce
pvesh get /cluster/sdn/zones --output-format yaml
pvesh get /cluster/sdn/vnets --output-format yaml
sdn reload            # after editing /etc/pve/sdn/*.cfg
```

The trap: VXLAN/EVPN gives you "one L2 across sites", which people then use to
cluster Proxmox across those sites. Don't — see `docs/05-runbooks.md#cross-site`.
EVPN is for *guest* networks, not for corosync.

## Ceph networks

Two separate networks, both on `bond1`:

```ini
# config/ceph/ceph.conf
public_network  = 10.40.30.0/24      # MON/MGR/clients: RBD from nodes, dashboards
cluster_network = 10.40.31.0/24      # OSD<->OSD: replication, recovery, backfill
osd_pool_default_size = 3
osd_pool_default_min_size = 2
```

Why split them:

- Replication/backfill is bursty and can saturate a link. Sharing it with client
  I/O means a single OSD replacement slows every VM on the cluster.
- The cluster network is CPU-friendly (jumbo frames reduce interrupts ~6×).
- Traffic math: an app writing 100 MB/s with `size=3` produces ~300 MB/s of
  cluster-network traffic (**2.4 Gbps**) plus recovery headroom. A 1 GbE storage
  network is therefore a 30 MB/s write ceiling; 2×25G LACP is appropriate.

```bash
ceph osd df tree          # capacity and per-OSD utilization
ceph -s                   # recovery/backfill progress, pg states
ceph osd perf             # commit/apply latency (slow OSD shows up first here)
```

Set `osd_client_watch_timeout` default; leave tunables alone unless you have a
reason — PVE's `pveceph` sets sane ones.

## Migration traffic

Live migration copies RAM (and, with local disks, changed blocks) between nodes:

```bash
# restrict migration to the storage bond (never the colo transit link)
pvesh set /nodes/pve1/migrate --network 10.40.30.0/24
```

A VM with 32 GiB RAM and a 10 Gbps effective path migrates in roughly
`(RAM + dirty rate) / bandwidth`; with `--with-local-disks` add the disk delta.
On a 1500-MTU management VLAN shared with the API, migration is the flow that
makes the UI feel "slow" for everyone else — another reason bond1 exists.

## Firewall layering

Four layers, each with a different job:

| Layer | Where | Job |
|---|---|---|
| Upstream ACL / L3 firewall | VLAN 10 nexthop | allow only 8006/tcp + your admin ranges to the PVE UI; block 22 from the internet |
| PVE **datacenter** firewall | `config/firewall/cluster.fw` | global IPSets, security groups, default policies |
| PVE **node** firewall | `config/firewall/host.fw` | per-host services (SSH from jump host, corosync between cluster IPs, Ceph on bond1) |
| PVE **VM/CT** firewall | guest config (`fwbr`/`fwip`) | east-west policy between guests; IPSet-based allow lists |

```ini
# datacenter level
[OPTIONS]
enable: 1

[IPSET management]
10.40.10.0/24
203.0.113.10          # jump host / VPN endpoint

[group pve-core]
IN ACCEPT -source +management -p tcp -dport 8006   # web UI/API
IN SSH(ACCEPT) -source +management                  # 22
IN ACCEPT -source 10.40.30.0/24 -p tcp -dport 6789 # ceph dashboard (optional)
```

Two details that save incidents:

- **Enable the firewall at datacenter level first, with an allow rule for your own
  access**, then per node. Enabling a deny-all default while logged in over SSH
  ends the session and the node's reachability with it.
- **`IPFilter`** on a VM's NIC (anti-spoofing) stops a compromised guest from
  sending packets with another guest's source IP — cheap, and it makes the
  firewall rules mean something.

## Routing, NAT and the internet edge

- PVE nodes are **not** routers. Default gateway on `vmbr0`; all inter-VLAN routing
  happens on the L3 firewall.
- Guest VLANs are routed, not NATed, internally. NAT only at the edge for
  outbound internet, with a `/29` (or BGP session) for inbound services.
- Inbound for a guest: DNAT on the edge to the guest IP, and the guest lives in
  VLAN 60 (DMZ) — never in `vm-prod`.
- If you have a real `/28` and BGP with the colo: put a VIP on the edge and keep
  PVE nodes on private addresses; exposing `8006` publicly is a brute-force and
  CVE magnet.

## Colo ↔ home: what crosses the link and what must not

WireGuard site-to-site (see [`../wireguard/`](../wireguard)), MTU **1420** inside the
tunnel (1500 − 60 IPv4/UDP overhead − slack for PPPoE).

| Traffic | Crosses? | Why |
|---|---|---|
| Management (SSH, PVE API of the *other* site) | yes, via the tunnel, jump-host only | convenience, audited |
| Prometheus scraping the other site | yes | one Grafana for both sites, remote-write over the tunnel |
| PBS sync (colo → home) | yes, scheduled, bandwidth-limited | the offsite copy that makes 3-2-1 real |
| Corosync | **never** | 1–5 ms RTT + jitter stalls pmxcfs; a WAN blip turns into a split-brain |
| Ceph replication | **never** | `size=3` across a WAN multiplies RTT into every write; use PBS sync instead |
| Live migration | **never** | migration traffic over a metered WAN link is how you buy a bandwidth bill |

Subnet discipline between sites: **no overlapping ranges.** Colo uses
`10.40.0.0/16`, home uses `10.50.0.0/16`. Two sites with `192.168.1.0/24` is a
guaranteed day of debugging the first time you need a route that isn't in the
tunnel.

If you must have one pane of glass, federate: two clusters, two PBS, one
Prometheus scraping both (or `remote_write`), and a script that compares backup
ages across sites (`scripts/cluster-audit.sh --remote`).

## IPv6 and name resolution

- Give PVE nodes static A **and** AAAA records; corosync prefers IPv4 (`ip_version:
  ipv4`) while guests may be dual stack.
- `pvecm updatecerts` uses hostnames — if DNS is wrong, node certificates are wrong
  and the UI shows "permission denied" on some nodes only.
- NTP: chrony on every node, pointing at the L3 firewall or a local stratum-2.
  Ceph and corosync both dislike time drift, and ticket-based auth (Kerberos in a
  guest) fails silently with 5-minute skew.

## Troubleshooting by layer

```bash
# link / bond
ip -br link; cat /proc/net/bonding/bond0; ethtool -S eno1 | grep -E 'err|drop'
# vlan / bridge
bridge vlan show; bridge link; ip -d link show vmbr0
# mtu (the silent killer)
ping -M do -s 8972 -c2 10.40.30.12
# corosync
corosync-cfgtool -n; corosync-cfgtool -s; journalctl -u corosync -n 100
# ceph
ceph -s; ceph osd perf; ceph daemon osd.0 perf dump | head
# guest path
qm config 100 | grep -E 'net|bridge|tag'; tcpdump -i vmbr0 -nn 'vlan 50'
```

| Symptom | First suspect |
|---|---|
| UI slow for everyone, guests fine | corosync RTT or packet loss (ring on a congested VLAN) |
| Ceph "slow ops", backfill never finishes | MTU mismatch on bond1, or a saturated single link |
| One guest cannot reach anything | VLAN not in `bridge-vids`, or the L3 firewall's ACL |
| Migration takes hours | migration network unset, traffic crossing the colo transit |
| Node drops out at the same time each night | backup job saturating the bond ring0 shares |

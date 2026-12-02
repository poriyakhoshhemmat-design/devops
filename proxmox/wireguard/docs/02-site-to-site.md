# 02 — Site-to-site: two endpoints, one routed link

Two sites, two Proxmox clusters, one tunnel. This document is the design; the
configs next to it are the concrete files.

## Topology choices

| Shape | When | Cost |
|---|---|---|
| **Point-to-point** (2 peers) — used here | exactly two sites | simplest; adding a third site means editing both files |
| **Hub** (1 hub, n spokes) — `../configs/hub.conf` | several sites or admins, one reachable endpoint | hub is a single point for *management*, not for data |
| **Mesh** (every pair) | latency matters and every site has a public endpoint | N×(N−1)/2 peer blocks, key sprawl |
| **Controller** (Tailscale/Headscale/NetBird) | roaming users, >~10 peers, needs SSO/ACLs | a service to run, and a dependency you did not have |

For two sites the point-to-point file is correct. The moment you need a third
site or a rotating set of admins, move to the hub config rather than copying peer
blocks into two files.

## Subnet plan (no overlaps, ever)

| Site | Cluster prefixes | Tunnel address |
|---|---|---|
| A — colocation | `10.40.0.0/16` (mgmt 10.40.10.0/24, ceph 30/31, backup 10.40.70.0/24) | `10.99.0.1/30` |
| B — home | `10.50.0.0/16` (lab 10.50.10.0/24, pbs 10.50.20.0/24) | `10.99.0.2/30` |
| admins | `10.99.0.16/28` (road-warrior peers) | .17, .18, … |

Overlapping ranges (both sites using `192.168.1.0/24`) cannot be fixed by NAT
without breaking DNS, logs and reverse lookups. Pick disjoint ranges before the
first byte crosses the link.

## Routing, not bridging

```
site A router/host:  route 10.50.0.0/16 via wg0     (AllowedIPs on the peer does this)
site B router/host:  route 10.40.0.0/16 via wg0
```

| Approach | Verdict |
|---|---|
| routed subnets (above) | correct: unicast only, no broadcast storms, MTU predictable |
| bridged L2 over the tunnel (VXLAN/GRE) | works for guests, **never** for corosync/Ceph; every broadcast becomes a WAN packet |
| NAT on both sides | hides the problem and breaks logs, DNS and return paths |

WireGuard has no ARP: if you bridge, you are running a proxy-ARP hack on top. For
this platform the tunnel is routed only — the clusters are independent.

## Traffic matrix (the actual policy)

| Flow | Direction | Port | Allowed | Notes |
|---|---|---|---|---|
| SSH to far-site nodes | A⇄B | tcp/22 | yes, from jump host `10.99.0.1` | key auth only |
| PVE API (federation/dashboards) | A⇄B | tcp/8006 | yes, from `10.99.0.1` | never from the internet |
| PBS API (sync) | A→B | tcp/8007 | yes, from colo PBS | one-way sync job |
| Prometheus scrape far site | A→B | tcp/9100, 9221 | yes | node_exporter + pve-exporter |
| Grafana on the admin laptop | admin→A | tcp/3000 | yes, split tunnel | |
| Guest application traffic | — | — | **no** | separate public ingress |
| corosync, Ceph, migration | — | — | **no** | intra-site only |

Firewalling lives in nftables on both endpoints, not in `AllowedIPs`:

```bash
# a minimal input policy on the colo endpoint
nft add table inet wg
nft add chain inet wg input '{ type filter hook input priority 0; }'
nft add rule inet wg input iif wg0 ip saddr 10.99.0.2 tcp dport { 22, 8006 } accept
nft add rule inet wg input iif wg0 drop
```

## Endpoint configuration, both sides

```ini
# configs/site-colo.conf (A)
[Interface]
Address = 10.99.0.1/30
ListenPort = 51820
PrivateKey = <COLO_PRIVATE_KEY>
MTU = 1420

[Peer]
PublicKey = <HOME_PUBLIC_KEY>
Endpoint = home.example.net:51820
AllowedIPs = 10.99.0.2/32, 10.50.0.0/16
```

```ini
# configs/site-home.conf (B, behind NAT)
[Interface]
Address = 10.99.0.2/30
ListenPort = 51820
PrivateKey = <HOME_PRIVATE_KEY>
MTU = 1420
PersistentKeepalive = 25

[Peer]
PublicKey = <COLO_PUBLIC_KEY>
Endpoint = colo.example.net:51820
AllowedIPs = 10.99.0.1/32, 10.40.0.0/16
```

| Detail | Why exactly that |
|---|---|
| `/30` on `wg0` | two usable addresses, nothing to assign by accident |
| `PersistentKeepalive` only on the NATted side | the public side has nothing to keep open; both sides keeps two streams of noise |
| no `AllowedIPs = 0.0.0.0/0` on either | that would hijack each site's internet route |
| `MTU = 1420` | see the arithmetic in `../docs/01-concepts.md` |
| endpoint by DNS name on B | the colo has a static address; home does not, and B is the one behind NAT |

## Rollout without an outage

1. **Bring the tunnel up on both sides** with no routes yet (`AllowedIPs = 10.99.0.0/30` only).
2. `wg show` → handshake, then `ping 10.99.0.2` → the tunnel itself works.
3. MTU test (`ping -M "do" -s 1392`) → path is clean at 1420.
4. Add the routed prefixes to `AllowedIPs` and restart `wg-quick@wg0`.
5. Verify one service end to end (Prometheus scrape of the far side).
6. Only then enable the PBS sync job and the cross-site alerts.

Reversing that order is how people end up debugging "the backup job hangs" when
the real answer was an MTU mismatch discovered four layers up.

## Site router or host?

| Option | Trade-off |
|---|---|
| run `wg0` on both PVE nodes (used here, one node per site acting as the endpoint) | no extra hop; if that node reboots, cross-site management blips until it returns |
| run it on the site's L3 firewall/router | survives PVE maintenance; one more place to configure, and it must not be the same box that does NAT for the cluster |

Either is fine — what matters is that the tunnel is **not** in the path of any
guest traffic and that losing it never affects quorum.

# 01 — Concepts: what WireGuard is, and what it refuses to do

WireGuard is a small in-kernel VPN that does exactly one thing: authenticate two
peers and move IP packets between them. Everything surprising about it follows
from how little it does.

## The handshake

```
peer A                                                      peer B
  │ ── handshake initiation (encrypted, ephemeral Curve25519) ─▶ │
  │ ◀──────── handshake response (ephemeral + session key) ────── │
  │ ── transport data: ChaCha20-Poly1305, per-session keys ─────▶ │
```

| Property | Value | Consequence |
|---|---|---|
| transport | UDP only | no TCP fallback; blocked UDP = no tunnel |
| handshake | every 2 min rekey (`REKEY_AFTER_TIME` = 120 s) | `latest handshake` older than ~3 min means it is broken, not "idle" |
| keepalive | 25 s, **only when configured** | needed to hold NAT mappings; useless between two public endpoints |
| state | stateless (no connection tracking) | peers can roam: the endpoint is updated when a valid packet arrives |
| crypto | Curve25519, ChaCha20-Poly1305, BLAKE2s, SipHash24 | fixed — there is nothing to negotiate and nothing to weaken |
| MTU | must be set explicitly | the single most common "it works, but slows down/stalls" cause |

Keys are not certificates: there is no chain of trust, no revocation list, no
expiry. A public key in a config is trusted exactly as long as it is there.

## `AllowedIPs` is a routing table, not an ACL

This is the concept people get wrong, and it causes outages rather than
vulnerabilities:

| Where | What `AllowedIPs` means |
|---|---|
| **outgoing** packet | match destination → send via this peer (a route) |
| **incoming** packet | accept only if the **source** matches (a filter) |

So on a server peer:

```ini
[Peer]
PublicKey = <laptop>
AllowedIPs = 10.99.0.3/32        # this peer may send from, and receive, this address
```

and on the client:

```ini
[Peer]
PublicKey = <server>
AllowedIPs = 10.50.0.0/16        # everything to the far site goes through the tunnel
# AllowedIPs = 0.0.0.0/0, ::/0   # full tunnel: ALL traffic, including internet
```

Consequences worth stating plainly:

- Adding `0.0.0.0/0` to a **site router's** peer makes the router send all traffic
  — including its own internet — to the other site. When that tunnel drops, the
  site loses internet, not just the tunnel.
- Two peers claiming the same range is undefined behaviour: the kernel uses the
  most specific match, and the "wrong" peer silently steals the traffic.
- `AllowedIPs` does **not** firewall the tunnel: it only gates what each peer may
  send. Firewalling still belongs in nftables/ufw and the site firewall.

## MTU: the arithmetic that explains "it works, then hangs"

The tunnel adds 60 bytes to every packet:

```
outer Ethernet/IP MTU 1500
  − 20  outer IPv4 header
  −  8  UDP header
  − 32  WireGuard header + Poly1305 tag
  ─────
    1440  usable inside the tunnel
```

| Path | Outer MTU | Safe tunnel MTU |
|---|---|---|
| plain Ethernet | 1500 | **1440** |
| PPPoE (common on home fibre) | 1492 | **1432** |
| IPv6 outer | 1500 | 1420 (40-byte outer header) |
| default recommendation | — | **1420** (headroom for tunnels-in-tunnels) |

Why 1420 in these configs: the home side is behind a consumer link, and 20 bytes
of slack costs nothing while preventing the classic failure — TCP handshake fine,
small pings fine, large responses (TLS, HTTP, database rows) silently dropped by a
path that cannot fragment 1500-byte packets.

Test it, don't guess:

```bash
ping -M "do" -s 1392 -c3 10.99.0.2    # 1392 + 28 (ICMP/IP) = 1420 inside the tunnel
ping -M "do" -s 1400 -c3 10.99.0.2    # should fail if MTU is 1420 - that is the proof
```

## What WireGuard deliberately does not do

| Not provided | Use instead |
|---|---|
| key distribution / CA / expiry | a controller (Tailscale, Headscale, NetBird) or config management + rotation runbook |
| dynamic routing (BGP/OSPF) | static routes, `AllowedIPs`, or Babel/BIRD over the tunnel if you must |
| multicast/broadcast (no ARP over the tunnel) | route the subnets; do not try to bridge L2 (use VXLAN-in-WireGuard *only* for guests, never for corosync) |
| TCP/443 fallback through hostile networks | a TCP relay/obfuscator, or accept that UDP is required |
| per-peer bandwidth shaping | `tc` on `wg0`, or the PBS `--rate` limit |
| user/auth semantics (who may connect) | one key per device, revoked by removing the peer block |

## Where this tunnel sits in the platform

```
admin laptop ──split tunnel──▶ wg0 ══ internet ══▶ site A (colo)
                                                    │ management, metrics
site B (home) ──────────────▶ wg0 ═════════════════▶│ PBS sync (one-way)
                                                    │ no corosync, no ceph, no migration
```

| Traffic | Allowed | Why |
|---|---|---|
| SSH/PVE API to the far site | yes, jump host only | operations convenience |
| Prometheus scrape / remote_write | yes | one dashboard for both sites |
| PBS sync | yes, rate limited | the offsite copy |
| corosync / Ceph / live migration | **no** | they need sub-2 ms and no jitter (`../../docs/01-cluster-design.md`) |
| guest application traffic | no | keep product traffic off the management tunnel |

# wireguard — the link between the two sites

WireGuard is the tunnel that connects the colocation cluster to the self-hosted
one: management access, Prometheus scraping, and PBS sync. It is also the one
network component in this repository that is *easy to configure wrongly in a way
that looks fine* — a handshake completes, pings work, and then a 1.5 kB upload
silently dies.

```
   site A: colo                    site B: home (behind NAT)
   ┌─────────────────┐             ┌──────────────────┐
   │ wg0 10.99.0.1/30│◀───────────▶│ wg0 10.99.0.2/30 │
   │ UDP 51820       │  ChaCha20   │ PersistentKeepalive 25
   │ 10.40.0.0/16    │             │ 10.50.0.0/16     │
   └─────────────────┘             └──────────────────┘
     management · metrics · PBS sync  ── never corosync, Ceph or migration
```

## Why WireGuard here and not IPsec or OpenVPN

| | WireGuard | IPsec (strongSwan) | OpenVPN |
|---|---|---|---|
| Config size | one file, two peers, 4 keys | IKE proposals, SAs, certs/PSKs | CA, certs, tls-crypt, options |
| Crypto | fixed, modern (Curve25519, ChaCha20-Poly1305, BLAKE2s) — nothing to misconfigure | negotiable, easy to weaken | negotiable, TLS stack |
| Transport | UDP only, stateless handshakes | UDP/ESP (NAT-T 4500) | TCP or UDP |
| Roaming/NAT | endpoint updates on the fly | needs NAT-T tuning | reconnect logic |
| Userspace | in-kernel, ~4k lines | in-kernel | userspace process |
| Cost here | fits a 2-site link with 3 peers | overkill | more moving parts |

The trade-off is real: WireGuard has **no** multi-hop routing, no certificate
authority, no built-in key distribution, and no TCP fallback. For a fixed site to
site link plus a handful of admins, that is a feature. For a large roaming fleet,
you put a controller in front of it (Tailscale/NetBird/Headscale) instead of
hand-managing keys — see `docs/04-operations.md`.

## Contents

| Path | What it is |
|---|---|
| [`docs/01-concepts.md`](docs/01-concepts.md) | handshake, keys, `AllowedIPs` as a routing table, MTU arithmetic, keepalive, what WireGuard does *not* do |
| [`docs/02-site-to-site.md`](docs/02-site-to-site.md) | hub vs mesh, subnet planning, routing without NAT, split-tunnel policy, the exact traffic matrix for these sites |
| [`docs/03-remote-access.md`](docs/03-remote-access.md) | road-warrior peers, full vs split tunnel, DNS, kill switch, QR for mobile, per-peer isolation |
| [`docs/04-operations.md`](docs/04-operations.md) | monitoring handshakes, key rotation, upgrades, MTU/NAT troubleshooting, when to abandon manual keys |
| `configs/site-colo.conf`, `configs/site-home.conf` | the two site endpoints used by this platform |
| `configs/hub.conf` | a hub with several peers (add a site or an admin without a new file) |
| `configs/road-warrior.conf` | a laptop/phone peer, split tunnel |
| `scripts/wg-status.sh` | read-only: per-peer handshake age, rx/tx, verdict; exits 1 when a peer is stale |
| `scripts/wg-keygen.sh` | generates a keypair into a 600 file — never prints the private key to the terminal |
| `scripts/wg-audit.sh` | static safety review of the configs: default-route leaks on servers, keepalive on both sides, missing MTU, keys in git |
| `runbooks/` | tunnel-down triage, key rotation, peer compromise |

## Quick start

```bash
# 1. keys (on each host, never in the repo)
./scripts/wg-keygen.sh colo          # writes /etc/wireguard/colo.key + .pub, mode 600

# 2. configs
sudo install -m 600 configs/site-colo.conf /etc/wireguard/wg0.conf   # edit keys/endpoint first
sudo systemctl enable --now wg-quick@wg0

# 3. prove it, in this order
sudo wg show                                   # handshake within 2 min?
sudo ./scripts/wg-status.sh                    # per-peer verdict
ping -M "do" -s 1392 -c3 10.99.0.2             # MTU inside the tunnel
ping -c3 10.50.10.11                            # routed far-side address
sudo ./scripts/wg-audit.sh                     # config smells

# 4. then the services the tunnel exists for
curl -sf http://10.50.0.41:9090/-/ready         # far-side Prometheus
```

## The two rules that matter

1. **Never add `0.0.0.0/0` to a server peer's `AllowedIPs`.** It is not a firewall
   rule, it is a route: it tells the kernel to send *everything* to that peer.
   On a site router that means the whole site's internet goes through a tunnel
   that may be down.
2. **Nothing latency-sensitive goes over this link.** Corosync, Ceph and live
   migration stay inside a site (`../docs/09-colocation-and-selfhosting.md`). The
   tunnel carries management, metrics and backups, and losing it must never page
   someone about quorum.

## What has not been run here

The handshake figures in the docs are what `wg show` reports on a live link. No live tunnel
was exercised in the environment this was written in — the configs and the MTU arithmetic
are the artefact, and the first thing to check on a real pair of sites is that the handshake
happens at all (`wg show` says `latest handshake:` within a minute if the keys and endpoints
are right).

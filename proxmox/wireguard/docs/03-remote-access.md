# 03 — Remote access: admins, laptops, phones

The site link gets you between clusters. This is how a human gets in without
exposing port 22 or 8006 to the internet.

## One key per device, one peer per device

| Rule | Reason |
|---|---|
| a keypair per device, never shared | revoking "the stolen laptop" must be possible without breaking everyone |
| peer name in the comment (`# laptop-poriya`) | `wg show` is unreadable otherwise; the comment is your inventory |
| fixed tunnel IP per peer (`10.99.0.17/32`) | firewall rules and audit logs need a stable identity |
| `AllowedIPs = <peer>/32` on the hub | a peer may only source its own address — no lateral spoofing |
| rotate when a device is lost, not when convenient | see `../runbooks/peer-compromise.md` |

## Split tunnel (recommended) vs full tunnel

```ini
# split: only the sites' prefixes go through the tunnel
AllowedIPs = 10.40.0.0/16, 10.50.0.0/16, 10.99.0.0/28
DNS = 10.40.10.53

# full: all traffic, including internet, is tunnelled
# AllowedIPs = 0.0.0.0/0, ::/0
```

| | Split tunnel | Full tunnel |
|---|---|---|
| Internet speed | native | limited by the colo link and its latency |
| Privacy on hostile Wi-Fi | no protection for general browsing | everything is encrypted to the colo |
| Access to internal names | works via `DNS =` | works, and DNS is enforced |
| Typical use | day-to-day admin | travel, untrusted networks, compliance |

If you use **full tunnel**, two things must be true or the VPN becomes a brick:

1. the server peer's `AllowedIPs` includes the client's `/32` **and** the colo
   performs NAT for outbound traffic from `10.99.0.0/28`;
2. `DNS =` points at a resolver reachable *through* the tunnel, and the client's
   kill switch (below) allows DHCP + the resolver, otherwise DNS dies first and
   everything looks broken.

## Kill switch (leak prevention)

On a laptop with a full tunnel, a dropped tunnel otherwise means traffic silently
falls back to the hotel Wi-Fi. `wg-quick` does not do this for you; the pattern is
a firewall rule that only permits the encrypted UDP flow plus the tunnel:

```bash
# nftables snippet for a Linux client - allow WG handshake, block everything else
nft add table inet wgkill
nft add chain inet wgkill out '{ type filter hook output priority 0; }'
nft add rule inet wgkill out oifname "wg0" accept
nft add rule inet wgkill out udp dport 51820 accept          # the handshake itself
nft add rule inet wgkill out udp dport 53 ip daddr <resolver> accept
nft add rule inet wgkill out oifname "lo" accept
nft add rule inet wgkill out drop
```

On phones, the WireGuard app's "On-Demand" (iOS) / "Always-on VPN" (Android) is the
equivalent — but only for full-tunnel profiles, and only if `Excluded routes` is
empty.

## Generating a peer

```bash
# server side (hub)
./scripts/wg-keygen.sh laptop-poriya          # creates 600-mode key files
./scripts/wg-peer-add.sh laptop-poriya 10.99.0.17   # if present, else by hand:

# then append to the hub config
[Peer]
# laptop-poriya (2026-12)
PublicKey = <derived from the client's private key>
AllowedIPs = 10.99.0.17/32
```

On the client, the same keypair's **public** key is what the server needs — the
private key never leaves the device. If you generated the pair on the server for
convenience (common for phones), deliver it as a QR code and delete it from the
server afterwards:

```bash
qrencode -t ansiutf8 < laptop-poriya.conf     # scan with the WireGuard app
shred -u laptop-poriya.conf                    # do not leave it on disk
```

## Phone/laptop profile template

`../configs/road-warrior.conf` is the split-tunnel template:

```ini
[Interface]
PrivateKey = <CLIENT_PRIVATE_KEY>
Address = 10.99.0.17/32
DNS = 10.40.10.53
MTU = 1420

[Peer]
PublicKey = <HUB_PUBLIC_KEY>
Endpoint = colo.example.net:51820
AllowedIPs = 10.40.0.0/16, 10.50.0.0/16, 10.99.0.0/28
PersistentKeepalive = 25        # clients are almost always behind NAT
```

Notes that prevent most support tickets:

- `Address` must match the server's `AllowedIPs` for that peer, or the handshake
  succeeds and every packet is dropped.
- `MTU = 1420` on the client too — the client's TCP stack is the one that has to
  keep packets under the tunnel's limit.
- Do not reuse a site's `/30` address for a client: the hub config would then have
  two peers claiming overlapping ranges.
- Keep `DNS` on a resolver that is reachable *before* the tunnel is up, or set the
  client to use the tunnel DNS only as a fallback.

## Revoking access

```bash
# 1. remove the peer block from the hub config
# 2. reload
wg syncconf wg0 <(wg-quick strip wg0)
# 3. confirm the peer is gone and its handshake is not re-established
wg show wg0
```

Removing the peer drops its ability to complete a handshake; in-flight sessions
die within the rekey window (~2 min). Rotating the hub's *own* key requires
updating every peer — which is why it is the last resort, not the first move.

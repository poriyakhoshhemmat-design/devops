# 04 — Operations: monitoring, rotation, MTU and NAT debugging

The tunnel is invisible when it works. This is how you make it *visible* enough to
page on, and how you fix it when it is not.

## What to monitor

| Signal | Command / source | Alert when |
|---|---|---|
| handshake age per peer | `wg show` → `latest handshake` | older than 4 min (rekey is 2 min) |
| bytes moving | `wg show` → transfer rx/tx | rx increases but tx flat (one-way path) |
| PBS sync outcome | PBS task log | failed twice in a row |
| tunnel MTU | active probe: `ping -M "do" -s 1392` | fails while 1000-byte ping works |
| far-site scrape | Prometheus `up{site="home"}` | down > 5 min |

```bash
# one-liner health check used by scripts/wg-status.sh
sudo wg show wg0 dump     # interface \t key \t port \t fwmark \t peer \t psk \t endpoint \t allowed \t handshake \t rx \t tx
```

`wg show` requires root for the private-key-free summary; the script handles that
by using `sudo -n` and degrading to a note when it cannot.

Prometheus, if you run the `observability/prometheus-stack` from this monorepo, can scrape
`node_exporter`'s textfile collector with the script's output — or simply alert on
`up{job="pbs-home"} == 0` and on a blackbox ICMP probe of `10.99.0.2`.

## Key rotation

| Trigger | Scope | Procedure |
|---|---|---|
| scheduled (yearly) | per peer | `../runbooks/key-rotation.md` |
| lost/compromised device | that peer only | `../runbooks/peer-compromise.md` |
| hub node reinstalled | hub key + every peer | planned window; all peer configs change |
| admin leaves | their peers | remove blocks, confirm no handshake |

Rotation is deliberately **not** automated here: a half-applied rotation is a
tunnel outage, and the runbook's four eyes catch that.

## MTU and NAT: the two failure families

### "It connects, small things work, big things hang"

Classic MTU. Symptoms: `ping` fine, `ssh` connects then stalls on large output,
TLS handshakes succeed but `curl` hangs, database queries with big result sets
time out.

```bash
# from each side, inside the tunnel
ping -M "do" -s 1400 -c2 10.99.0.2      # expect FAIL at 1420 tunnel MTU
ping -M "do" -s 1392 -c2 10.99.0.2      # expect OK  (1392+28 = 1420)
# and to the far side's routed addresses
ping -M "do" -s 1392 -c2 10.50.10.11
```

| Finding | Cause | Fix |
|---|---|---|
| 1392 fails, 1200 works | PPPoE/1492 upstream, or another tunnel in the path | `MTU = 1360` (or measured max), and set the same on clients |
| works inside the tunnel, fails to routed addresses | MSS clamping missing on the far-side router | `nft ... tcp option maxseg size set rt mtu` or `iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu` |
| intermittent, only under load | path MTU discovery blackholed by an ICMP-filtering firewall | allow ICMP `fragmentation needed` (type 3 code 4) |
| fixes itself after a minute | PMTUD cached, then expired | still MTU; fix the value, do not rely on the cache |

### "Handshake works, no traffic"

| Check | Meaning |
|---|---|
| `wg show` shows a handshake but `tx` grows and `rx` does not | return path broken: far-side firewall, missing `AllowedIPs` for *this* peer's address, or asymmetric routing |
| handshake never appears | UDP blocked upstream, wrong endpoint, wrong public key |
| handshake appears, then 3 minutes later nothing | `PersistentKeepalive` missing on the NATted side, mapping expired |
| `ping` to tunnel address works, to routed subnet does not | `AllowedIPs` on the receiving peer lacks the source range, or no forward/route on the far side |
| traffic from the *far* side cannot come back | far site's `AllowedIPs` is missing your prefix (routing is per-direction) |

## Upgrades and reloads

```bash
# apply config changes without dropping other peers' sessions
wg syncconf wg0 <(wg-quick strip wg0)
# kernel/userspace module versions
wg --version; modinfo wireguard 2>/dev/null | head -3
```

`wg syncconf` is safe for adding/removing peers; changing an existing peer's
`AllowedIPs` may briefly interrupt its flows. Restarting `wg-quick@wg0` drops
every session — fine at 04:00, not while a restore is running over the link.

## When to stop hand-managing keys

Move to a controller (Headscale, Tailscale, NetBird) when any of these is true:

- more than ~10 peers, or peers that come and go (contractors, field devices);
- you need SSO/2FA at the network layer rather than at PVE;
- ACLs per user/group, not per public key;
- audit requirements ("who connected, when") without log archaeology.

Until then, this directory is genuinely the smaller system — but the day you have
three sites and twelve admins, manual peer blocks become the incident.

## Failure-mode summary

| Symptom | First command | Usual cause |
|---|---|---|
| tunnel down, `wg show` empty | `systemctl status wg-quick@wg0`, `journalctl -u wg-quick@wg0` | config not loaded: bad key line, wrong interface name |
| handshake stale, traffic still flowing | `wg show` | cached session; it will rekey — no action if data moves |
| one peer dead, others fine | `wg show wg0` per peer | that peer's key changed, or its NAT mapping |
| far-site services unreachable | `ip route get 10.50.10.11`, `nft list ruleset \| grep wg0` | route present but firewall drops, or MTU |
| everything works, backups slow | `wg show \| grep transfer` | no rate limit, or HDD-backed PBS (see `docs/04-backup.md` in the parent) |

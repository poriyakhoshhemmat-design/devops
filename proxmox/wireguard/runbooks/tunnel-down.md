# Runbook — tunnel down

**Scope:** the site-to-site tunnel between colocation and home is down, or a peer
has stopped handshaking. Cross-site nesting of clusters is covered in
`../../runbooks/cross-site.md`; this is the tunnel itself.

## 1. Which side are you on, and is it even down?

```bash
wg show                      # interfaces, peers, latest handshake per peer
./scripts/wg-status.sh       # same data with a verdict and exit code
ip -br a show wg0
ping -c3 10.99.0.2           # from colo; reverse address from home
```

| Finding | Meaning | Go to |
|---|---|---|
| no `wg0` interface | service not running / config not loaded | step 2 |
| interface up, `latest handshake: never` | keys or endpoints wrong, or UDP blocked | step 3 |
| handshake fresh, no ping | `AllowedIPs` / firewall | step 4 |
| ping ok, far subnet unreachable | routing, not the tunnel | step 5 |
| ping ok, big transfers stall | MTU | step 6 |

## 2. Interface missing

```bash
systemctl status wg-quick@wg0
journalctl -u wg-quick@wg0 -n 50 --no-pager
```

Common causes: a `PrivateKey` line with the `<...>` placeholder still in it, an
`Address` with no prefix, or a config file with Windows line endings (`dos2unix`).

## 3. Handshake never happens

```bash
wg show wg0                       # confirm the peer's public key and endpoint
ss -lunp | grep 51820             # is the listener bound?
nft list ruleset | grep -E '51820|udp'   # is UDP 51820 actually allowed in?
dig +short home.example.net       # does the far endpoint resolve?
```

| Test | Result | Action |
|---|---|---|
| `nc -zu <endpoint> 51820` fails from outside | UDP filtered upstream | open UDP 51820, or move the tunnel to a port you know is allowed |
| endpoint resolves to the wrong IP | stale DDNS | fix DNS/DDNS, restart `wg-quick@wg0` |
| wrong public key | keys swapped between devices | re-derive with `wg pubkey < keyfile` on both sides |
| works from colo→home but not home→colo | home behind NAT and no keepalive | add `PersistentKeepalive = 25` on the home side |

## 4. Handshake ok, no traffic

`AllowedIPs` is the filter *and* the route, per direction:

```bash
wg show wg0 | grep -A3 'peer:'
ip route get 10.50.10.11        # does the kernel route the far subnet via wg0?
```

- The **receiving** peer's `AllowedIPs` must contain the **source** address of the
  packet, or the kernel drops it silently.
- A missing far-side prefix in the *sending* peer's `AllowedIPs` means the packet
  never enters the tunnel at all.
- Firewall: `nft list ruleset | grep -i wg0` — a `drop` policy with no `iif wg0`
  accept rule looks exactly like this.

## 5. Tunnel works, far subnet does not

```bash
ip route show | grep -E '10\.50|wg0'
sysctl net.ipv4.ip_forward        # far side must forward if it is not the endpoint host
```

If the far side is a router, forwarding and a `FORWARD` accept rule for `wg0` are
required. If the tunnel terminates on a PVE node and the far subnet lives behind a
firewall, the route must point at that firewall's address *inside* the tunnel, not
at the tunnel address of the node.

## 6. MTU stalls (works, then hangs)

```bash
ping -M "do" -s 1392 -c2 10.99.0.2     # 1420 inside the tunnel: pass?
ping -M "do" -s 1400 -c2 10.99.0.2     # should fail - proves the limit
```

| Finding | Fix |
|---|---|
| 1392 fails | lower `MTU` on both ends (1360 for PPPoE + another tunnel in the path) |
| 1392 passes, applications still stall | MSS clamping missing on the far-side router: `TCPMSS --clamp-mss-to-pmtu` |
| only TLS/HTTP hangs | a firewall dropping ICMP `fragmentation needed` — allow ICMP type 3 code 4 |

## 7. Restoring service, in the right order

1. Tunnel handshake ↔ `.././scripts/wg-status.sh` all `ok`.
2. MTU ↔ the 1392 probe passes.
3. Far-side address ↔ `ping 10.50.10.11` (or your actual address).
4. One service ↔ far-side Prometheus `/ready`.
5. Then re-enable PBS sync and confirm a sync task completes.

Do not run a restore or a PBS sync as a "test" while the tunnel is flaky: a
half-written sync is one more thing to explain in the postmortem.

## 8. Record

- Which side went silent first, and the handshake age when you noticed.
- Whether the trigger was a reboot, an ISP change (endpoint IP/DDNS), or a config
  edit — the pattern tells you what to automate next.
- Time to detection: if it was longer than your alert window, the monitoring for
  this tunnel does not exist yet (`../docs/04-operations.md`).

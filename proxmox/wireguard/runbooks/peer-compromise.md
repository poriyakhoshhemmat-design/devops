# Runbook — peer key compromised

**Scope:** a private key (laptop, phone, or a site endpoint) may have leaked. A
WireGuard key cannot be scoped or throttled: whoever holds it **is** that peer,
with that peer's `AllowedIPs`. Treat it as an identity theft, not a config typo.

Assume the attacker can: complete handshakes, source traffic from the peer's
address, and reach anything the peer's routes and firewall rules allow.

## 1. Contain first (minutes, not hours)

```bash
# 1a. remove the peer from the live config immediately
sudo cp /etc/wireguard/wg0.conf /var/backup/wg0.conf.$(date +%s)
#    delete or comment the [Peer] block, or if you cannot edit safely:
sudo wg set wg0 peer <PUBLIC_KEY> remove
sudo wg show wg0                 # the peer must be gone

# 1b. firewall out the source address everywhere it was allowed
#     (nftables example on the colo endpoint)
nft add rule inet wg input ip saddr 10.99.0.17 drop
```

Removing the peer is enough to kill future handshakes; an **existing session**
can survive until rekey (~2 min), so the firewall rule is what closes the gap.

## 2. Assess what that peer could reach

| Question | Where to look |
|---|---|
| Which ranges did it route to? | `AllowedIPs` of that peer in `../configs/hub.conf` |
| Which services were open to it? | `nft list ruleset` — any rule with that source |
| What did it actually do? | `journalctl -u sshd`, PVE task log (`/var/log/pve/tasks`), PBS task log, Grafana/Prometheus access logs |
| Did it touch backups? | PBS `snapshot list` / sync job history for unexpected deletions |

Write the answers down before you fix anything: the log window closes as services
rotate logs.

## 3. Rotate, in this order

```bash
# 3a. new keypair for the replacement device
./scripts/wg-keygen.sh laptop-poriya-new /etc/wireguard

# 3b. add the new peer with a DIFFERENT tunnel address
#     (reusing the old address keeps firewall history ambiguous)
#     [Peer] AllowedIPs = 10.99.0.19/32

# 3c. apply
wg syncconf wg0 <(wg-quick strip wg0)
./scripts/wg-status.sh
```

If the compromised key was a **site endpoint** (e.g. the home router), scope is
bigger: rotate that endpoint's key, redistribute its new public key everywhere it
appears, and check whether the far cluster's management was reached during the
exposure window. Site endpoints also mean the attacker had network position, not
just a key — review firewall rules on both ends before restoring traffic.

## 4. Verify the attacker is out

```bash
./scripts/wg-status.sh                # only known peers, handshakes fresh
sudo wg show wg0 | grep -c 'peer:'    # count matches the inventory
journalctl -u sshd --since "-2h" | grep -c 10.99.0.17    # should now be 0 new
nft list ruleset | grep 10.99.0.17    # explicit drop still in place
```

Keep the drop rule for at least a full week, then remove it **after** rotating any
credentials that device might have held (SSH keys, PVE tokens, PBS tokens).

## 5. What else that device had

A tunnel key is rarely the only credential on a laptop:

| Credential | Action |
|---|---|
| SSH keys | remove the public key from `authorized_keys` on every host, not just PVE |
| PVE API tokens | `pveum user token remove <user> <token>` and issue new ones |
| PBS token / encryption key access | rotate the token; the PBS master key is offline, confirm it was not copied |
| Browser sessions | sign out all sessions in PVE (`pveum user ...`) and your IdP |
| Cloud/registry tokens | rotate whatever the device had in its environment files |

## 6. Prevent the repeat

- One key per device, with an owner and a date in the peer comment — you cannot
  revoke what you cannot name.
- Laptops: full-disk encryption, a kill switch, and split tunnel by default so a
  stolen device is not a route into production.
- Store private keys mode 600, never in git; `.././scripts/wg-audit.sh` fails the
  build if a real key is committed.
- Time-bound admin peers where the tooling allows it (a controller), so a forgotten
  laptop stops working on its own.

## 7. Postmortem questions

1. How was the key exposed (git, backup, chat, a shared device)?
2. How long between exposure and revocation? That gap is your real risk metric.
3. Did any alert fire? If not, what would have caught a handshake from an
   unexpected source?

# Runbook — cross-site: the tunnel is down / someone stretched the cluster

**Scope:** the WireGuard link between colocation and home fails, or an operator
tries to cluster PVE across it. Everything here assumes two **independent**
clusters (see `docs/09-colocation-and-selfhosting.md`).

## A. Tunnel down — sites otherwise healthy

Expected impact: management across sites, Prometheus scraping the far side, PBS
sync. **No guest impact.** That is the design.

```bash
wg show                       # handshake age, transfer counters
ip -br a show wg0
ping -c3 10.99.0.1            # from home; reverse from colo
```

| Symptom | Cause | Action |
|---|---|---|
| `latest handshake: 4 minutes ago`, no traffic | NAT mapping expired / endpoint changed | fix DDNS or endpoint IP; `PersistentKeepalive` on the NATted side only |
| handshake fresh, no ping | `AllowedIPs` missing the far prefix, or `nftables`/`ufw` blocking | check `AllowedIPs` both sides, then firewall counters |
| ping works, MTU fails (`ping -M do -s 1392`) | MTU mismatch inside the tunnel | set `MTU = 1420` on both `wg0` interfaces |
| tunnel flaps every few minutes | upstream link instability | check `mtr`, provider status; lower `PersistentKeepalive` interval |

PBS sync will resume on the next schedule; it is idempotent. Do not "catch up" by
removing the rate limit — that saturates the tunnel and breaks management access,
which is the thing you need to fix it.

## B. Tunnel down during a site incident

1. **Do not touch the healthy site's cluster.** A tunnel failure is not a quorum
   event: the two clusters do not vote together.
2. Site A (colo) unreachable and site B (home) reachable: restore from the home
   PBS (`runbooks/pbs-restore.md#5`), cut DNS, and record the RPO.
3. Site B unreachable: production stays on A; note that the offsite copy is now
   stale and re-run a sync when it returns.

## C. Someone stretched corosync across the tunnel (recovery)

Symptoms: `/etc/pve` writes hang, `corosync-cfgtool -n` shows ring RTT of 5–50 ms,
nodes intermittently leave and rejoin, the UI throws 500s on config changes.

```bash
corosync-cfgtool -s | grep -A2 RING       # RTT and loss per ring
pvecm status                              # quorum flapping?
journalctl -u corosync | grep -E 'retransmit|TOTEM|link' | tail -20
```

Recovery, in this order:

1. **Stop making writes** — pause automation, warn users.
2. **Remove the WAN ring from corosync at the colo side only**, leaving a local
   ring per site: edit `corosync.conf` (one node, bump `config_version`), then
   `systemctl restart corosync` on that node first, verify quorum, then the others.
3. Nodes that are across the tunnel must be **removed from the cluster**, not just
   silenced: `pvecm delnode <far-node>` (they become standalone nodes with their
   own guests — check for duplicated guest IDs!).
4. Rebuild the far side as its own cluster (`pvecm create`), restore its guests
   from PBS, and cut over DNS.
5. Only after both sides are stable: connect them with PBS sync and a metrics
   scrape, never with corosync.

## D. Preventing the next one

- Document the latency rule in the cluster README (`../docs/01-cluster-design.md`): if RTT > 2 ms, it is
  not a cluster link.
- If a site genuinely needs HA with the other, that is a job for application-level
  replication or PBS restores, not a stretched L2 cluster.
- Keep the two clusters' guest ID ranges disjoint (A: 100–199, B: 200–299). When a
  node is removed mid-incident, duplicate IDs are the difference between a clean
  cutover and a restore of the wrong disk.

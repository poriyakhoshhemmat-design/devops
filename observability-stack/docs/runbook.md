# Runbook

Every alert shipped in this repo has a section here. Format is deliberate:
what it means, the first three checks, then the usual causes. If an alert has
no runbook entry, it should not be firing.

## InstanceDown

Target unreachable for 2 minutes.

1. `curl -s http://<instance>/metrics | head` from the Prometheus host — is it a network problem or a dead service?
2. `systemctl status node_exporter` / `docker ps --filter name=node-exporter` on the target.
3. `ping <instance>` and `ss -lntp | grep 9100` — firewall, listening socket, MTU.

Usual causes: exporter crash-looped after an upgrade, host OOM, firewall rule
reloaded without the 9100 allowance, clock/TLS mTLS misconfig.

## HighCpuUsage

Above 85% for 15 minutes.

1. `top -b -n1 -o %CPU | head -15`
2. `docker stats --no-stream` if containers are involved.
3. `systemd-cgtop -m` for per-unit attribution.

Check load average against core count. High CPU with high iowait is a disk
problem; high CPU with high steal is a noisy-neighbour problem.

## BlackboxProbeFailed

Endpoint failed its probe 3 minutes running.

1. Reproduce from the exporter: `curl -s "http://blackbox-exporter:9115/probe?module=http_2xx&target=<url>"`.
2. Status code and error string are in `probe_http_status_code` / `probe_http_duration_seconds{phase="connect"}`.
3. For TLS failures, `openssl s_client -connect <host>:443 -servername <host>`.

## PostgresReplicationLag

WAL receiver more than 64MiB behind.

1. On the primary: `SELECT application_name, state, sync_state, pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn) FROM pg_stat_replication;`
2. On the replica: `SELECT now() - pg_last_xact_replay_timestamp();` and `tail -50 /var/log/postgresql/*.log`.
3. Network/disk: `iostat -x 5`, `iftop` on the replication link.

Causes: long-running transaction blocking WAL replay, replica disk saturation,
insufficient `max_wal_senders`, network flap. If lag keeps growing and the
replica cannot catch up, rebuild it with `pg_basebackup` rather than waiting.

## DiskWillFillIn24Hours

Linear extrapolation over 6h crosses zero within a day.

1. `du -xh --max-depth=2 / | sort -h | tail -20`
2. `lsof +L1 | head` — deleted-but-open files hidden behind a running process.
3. `docker system df` for image/volume/overlay growth.

Usually: no log rotation, Prometheus/Loki retention raised without a disk check,
container logs without a max-size driver (this repo sets one).

## TLSCertificateExpiringSoon / Expired

1. `echo | openssl s_client -connect <host>:443 -servername <host> 2>/dev/null | openssl x509 -noout -dates`
2. Renewal path: `certbot renew --dry-run` (VM) or `kubectl get certificaterequest -A` (cert-manager).
3. `systemctl list-timers | grep certbot` / `kubectl get challenges -A` — is the automation even running?

Expiring soon means the automation is broken, not that you should renew by hand
and move on.

## GaleraFlowControl

Cluster throttling writes: flow control paused more than 1s per 5 minutes.

1. `SHOW STATUS LIKE 'wsrep_flow_control_paused';`
2. Find the slowest node: compare `wsrep_local_recv_queue_avg` across nodes.
3. Disk latency on that node: `iostat -x 5`, `SHOW GLOBAL STATUS LIKE 'wsrep_local_cert_failures';`

Galera is only as fast as the slowest member. A single noisy disk drags the
whole cluster into flow control.

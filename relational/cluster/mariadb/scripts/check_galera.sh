#!/usr/bin/env bash
# Galera cluster health: membership, quorum, queue depth, flow control, SST state.
# Exit 1 when any node is not a healthy cluster member.
set -Eeuo pipefail

NODES="${GALERA_NODES:-mariadb-0 mariadb-1 mariadb-2}"
ROOT_PASSWORD="${MARIADB_ROOT_PASSWORD:-}"
QUEUE_WARN="${QUEUE_WARN:-5}"
FC_WARN="${FC_WARN:-0.05}"

q() {
  local node="$1" sql="$2"
  docker exec -e MYSQL_PWD="$ROOT_PASSWORD" "$node" \
    mariadb -uroot -N -B -e "$sql" 2>/dev/null
}

status=0

printf '== cluster membership ==\n'
for node in $NODES; do
  state=$(q "$node" "SHOW STATUS LIKE 'wsrep_cluster_status';" | awk '{print $2}')
  size=$(q "$node" "SHOW STATUS LIKE 'wsrep_cluster_size';" | awk '{print $2}')
  ready=$(q "$node" "SHOW STATUS LIKE 'wsrep_ready';" | awk '{print $2}')
  connected=$(q "$node" "SHOW STATUS LIKE 'wsrep_connected';" | awk '{print $2}')
  printf '  %-12s status=%-11s size=%-2s ready=%-4s connected=%s\n' \
    "$node" "${state:-UNREACHABLE}" "${size:-0}" "${ready:-NO}" "${connected:-NO}"
  if [ "${state:-}" != "Primary" ] || [ "${size:-0}" -lt 2 ] || [ "${ready:-}" != "ON" ]; then
    printf '  FAIL: %s is not a healthy cluster member\n' "$node" >&2
    status=1
  fi
done

printf '\n== replication queue (recv/send, lower is better) ==\n'
for node in $NODES; do
  recv=$(q "$node" "SHOW STATUS LIKE 'wsrep_local_recv_queue_avg';" | awk '{print $2}')
  send=$(q "$node" "SHOW STATUS LIKE 'wsrep_local_send_queue_avg';" | awk '{print $2}')
  printf '  %-12s recv_queue_avg=%-6s send_queue_avg=%s\n' "$node" "${recv:-n/a}" "${send:-n/a}"
  if [ -n "${recv:-}" ] && awk -v r="$recv" -v w="$QUEUE_WARN" 'BEGIN{exit !(r>w)}'; then
    printf '  WARN: %s receive queue %s above %s - node is the bottleneck\n' "$node" "$recv" "$QUEUE_WARN" >&2
    status=1
  fi
done

printf '\n== flow control ==\n'
for node in $NODES; do
  paused=$(q "$node" "SHOW STATUS LIKE 'wsrep_flow_control_paused';" | awk '{print $2}')
  printf '  %-12s flow_control_paused=%s\n' "$node" "${paused:-n/a}"
  if [ -n "${paused:-}" ] && awk -v p="$paused" -v w="$FC_WARN" 'BEGIN{exit !(p>w)}'; then
    printf '  WARN: cluster is throttling writes (paused %s > %s)\n' "$paused" "$FC_WARN" >&2
    status=1
  fi
done

printf '\n== certification failures (should stay flat unless writes race) ==\n'
for node in $NODES; do
  fails=$(q "$node" "SHOW STATUS LIKE 'wsrep_local_cert_failures';" | awk '{print $2}')
  printf '  %-12s cert_failures=%s\n' "$node" "${fails:-n/a}"
done

printf '\n== replica thread state ==\n'
for node in $NODES; do
  state=$(q "$node" "SHOW STATUS LIKE 'wsrep_local_state_comment';" | awk '{print $2}')
  printf '  %-12s state=%s\n' "$node" "${state:-n/a}"
  case "${state:-}" in
    Synced|"Donor/Desynced") ;;
    Joined|Joining|SST|"Initialized") printf '  INFO: %s is syncing (%s)\n' "$node" "$state" ;;
    *) printf '  FAIL: %s in state %s\n' "$node" "$state" >&2; status=1 ;;
  esac
done

exit "$status"

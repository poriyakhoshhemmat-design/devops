#!/usr/bin/env bash
# wg-status.sh — per-peer handshake age and throughput, with a verdict.
#
# Read-only. Exits 1 if a peer has gone quiet (default: > 240 s without a
# handshake), which is the only reliable "the tunnel is dead" signal: WireGuard
# is stateless, so traffic counters alone tell you nothing about liveness.
#
#   ./wg-status.sh              all interfaces
#   ./wg-status.sh wg0          one interface
#   STALE_AFTER=600 ./wg-status.sh   tolerate slower rekey on a sleeping laptop
set -uo pipefail

STALE_AFTER="${STALE_AFTER:-240}"

if ! command -v wg >/dev/null 2>&1; then
  echo "SKIP: wireguard-tools not installed (no wg command)"
  exit 0
fi

WG_SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  if sudo -n true 2>/dev/null; then WG_SUDO="sudo -n"; else
    echo "SKIP: need root (or passwordless sudo) to read wireguard state"
    exit 0
  fi
fi

ifaces="${1:-}"
if [ -z "$ifaces" ]; then
  ifaces=$($WG_SUDO wg show interfaces 2>/dev/null || true)
  [ -n "$ifaces" ] || { echo "SKIP: no wireguard interfaces are up"; exit 0; }
fi

now=$(date +%s)
bad=0

for iface in $ifaces; do
  printf '\n\033[1m%s\033[0m\n' "$iface"
  dump=$($WG_SUDO wg show "$iface" dump 2>/dev/null) || {
    echo "  FAIL: cannot read $iface"; bad=1; continue; }

  # Non-empty dump: first line is the interface, the rest are peers.
  peer_count=$(printf '%s\n' "$dump" | tail -n +2 | grep -c . || true)
  if [ "$peer_count" -eq 0 ]; then
    echo "  no peers configured"
    continue
  fi

  printf '  %-12s %-22s %-24s %8s %10s %10s  %s\n' \
    PEER ENDPOINT ALLOWED_IPS HANDSHAKE RX TX VERDICT

  # process substitution, not a pipe: a pipe would run this loop in a subshell
  # and the failure counter would never reach the exit code.
  # psk and keepalive are read to keep column alignment; they are not printed.
  # shellcheck disable=SC2034
  while IFS=$'\t' read -r pub psk endpoint allowed hs rx tx keepalive; do
    short="${pub:0:12}…"
    [ "$endpoint" = "(none)" ] && endpoint="-"
    [ -n "$allowed" ] || allowed="-"

    if [ "$hs" = "0" ]; then
      age="never"; verdict="FAIL no handshake"; bad=1
    else
      age_s=$(( now - hs ))
      if [ "$age_s" -lt 120 ]; then age="${age_s}s"
      elif [ "$age_s" -lt 3600 ]; then age="$(( age_s / 60 ))m"
      else age="$(( age_s / 3600 ))h"; fi

      if [ "$age_s" -gt "$STALE_AFTER" ]; then
        verdict="FAIL stale >${STALE_AFTER}s"; bad=1
      else
        verdict="ok"
      fi
      age="$age (${age_s}s)"
    fi

    printf '  %-12s %-22s %-24s %8s %10s %10s  %s\n' \
      "$short" "$endpoint" "$allowed" "$age" "$(numfmt --to=iec --suffix=B "$rx" 2>/dev/null || echo "${rx}B")" \
      "$(numfmt --to=iec --suffix=B "$tx" 2>/dev/null || echo "${tx}B")" "$verdict"
  done < <(printf '%s\n' "$dump" | tail -n +2)
done

printf '\ninterpretation:\n'
cat <<'NOTE'
  handshake every <=2 min is normal; "never" means the peer cannot reach you
  tx rising with rx flat  = return path broken (allowed-ips / firewall / NAT)
  rx rising with tx flat  = we send, they do not answer (wrong key or endpoint)
NOTE

exit "$bad"

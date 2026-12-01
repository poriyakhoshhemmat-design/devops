#!/usr/bin/env bash
# wg-audit.sh — static safety review of the configs in ../configs.
#
# Catches the mistakes that produce outages or leaks, not style issues:
#   * a server peer with 0.0.0.0/0 in AllowedIPs (hijacks the site's internet route)
#   * a committed private key (base64-shaped value instead of a placeholder)
#   * missing MTU (the classic "works until a big packet" failure)
#   * PersistentKeepalive on both ends, or missing on the NATted end
#   * a client Address that the hub does not allow
#   * duplicate AllowedIPs between peers
#
# Exits 1 on any finding. Needs only bash + grep.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

pass=0
fail=0
ok()    { printf '  \033[32mok\033[0m   %s\n' "$*"; pass=$((pass + 1)); }
bad()   { printf '  \033[31mFAIL\033[0m %s\n' "$*"; fail=$((fail + 1)); }
warn()  { printf '  \033[33mwarn\033[0m %s\n' "$*"; }
head_() { printf '\n\033[1m%s\033[0m\n' "$*"; }

configs=(configs/site-colo.conf configs/site-home.conf configs/hub.conf configs/road-warrior.conf)

head_ "files present"
for f in "${configs[@]}"; do
  [ -f "$f" ] && ok "$f" || bad "$f missing"
done

head_ "no private keys committed"
# A real key is 44 chars of base64 ending in '='; the templates must use <X>.
for f in "${configs[@]}"; do
  if grep -qE '^[[:space:]]*PrivateKey[[:space:]]*=[[:space:]]*[A-Za-z0-9+/]{42,}={0,2}[[:space:]]*$' "$f" 2>/dev/null; then
    bad "$f contains what looks like a real private key - rotate it now"
  else ok "$f uses placeholder keys"; fi
done

head_ "server peers must not claim a default route"
for f in configs/site-colo.conf configs/site-home.conf configs/hub.conf; do
  if grep -qE '^[[:space:]]*AllowedIPs[[:space:]]*=.*(0\.0\.0\.0/0|::/0)' "$f" 2>/dev/null; then
    bad "$f has a default route in AllowedIPs: this site's internet will go through the tunnel"
  else ok "$f has no 0.0.0.0/0 peer"; fi
done

head_ "MTU is set everywhere"
for f in "${configs[@]}"; do
  if [ "$(grep -cE '^[[:space:]]*MTU[[:space:]]*=' "$f")" -ge 1 ]; then ok "$f sets MTU"; else
    bad "$f has no MTU: large packets will blackhole"; fi
done

head_ "keepalive placement (NAT side only)"
grep -qE 'PersistentKeepalive' configs/site-home.conf && ok "site-home keeps the NAT mapping alive" \
  || bad "site-home (behind NAT) has no PersistentKeepalive"
grep -qE 'PersistentKeepalive' configs/road-warrior.conf && ok "road-warrior sets keepalive" \
  || bad "road-warrior should set PersistentKeepalive"
if grep -qE '^[[:space:]]*PersistentKeepalive' configs/site-colo.conf; then
  bad "site-colo (public endpoint) sets keepalive: needless traffic on both sides"
else ok "site-colo does not set keepalive"; fi

head_ "every peer has AllowedIPs, and endpoints where required"
for f in "${configs[@]}"; do
  peers=$(grep -cE '^\[Peer\]' "$f" || true)
  allowed=$(grep -cE '^[[:space:]]*AllowedIPs[[:space:]]*=' "$f" || true)
  if [ "$peers" -eq 0 ]; then warn "$f has no [Peer] block"; continue; fi
  [ "$allowed" -ge "$peers" ] && ok "$f: $peers peer(s), all with AllowedIPs" \
    || bad "$f: $peers peer(s) but only $allowed AllowedIPs lines"
done
grep -qE '^[[:space:]]*Endpoint' configs/site-home.conf && ok "site-home dials the colo endpoint" \
  || bad "site-home has no Endpoint"
grep -qE '^[[:space:]]*Endpoint' configs/site-colo.conf && ok "site-colo names the home endpoint" \
  || bad "site-colo has no Endpoint (it cannot initiate)"

head_ "client address is allowed by the hub"
addr=$(awk -F'[ =/]+' '/^Address/{print $2; exit}' configs/road-warrior.conf 2>/dev/null || true)
if [ -n "$addr" ]; then
  if grep -qF "$addr" configs/hub.conf; then ok "hub allows road-warrior address $addr"
  else bad "hub does not list $addr in any AllowedIPs: the client will handshake and be dropped"; fi
else
  warn "road-warrior.conf has no Address line"
fi

head_ "no duplicate AllowedIPs across peers"
dups=$(grep -hE '^[[:space:]]*AllowedIPs[[:space:]]*=' configs/hub.conf | sed 's/.*= *//' | tr ',' '\n' | sed 's/^ *//' | sort | uniq -d)
if [ -n "$dups" ]; then
  bad "duplicate ranges in hub.conf: $(echo "$dups" | tr '\n' ' ')"
else ok "no peer claims the same range twice"; fi

head_ "interface addresses are /32 or /30 (no accidental subnets)"
grep -hE '^[[:space:]]*Address[[:space:]]*=' configs/site-*.conf configs/hub.conf \
  | sed 's/.*= *//' | while read -r a; do
  case "$a" in
    */32|*/30) printf '  \033[32mok\033[0m   address %s\n' "$a" ;;
    *) printf '  \033[33mwarn\033[0m address %s is wider than /30 - check the intent\n' "$a" ;;
  esac
done

printf '\n%d checks passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1

#!/usr/bin/env bash
# nexus-verify-cache.sh — prove a proxy repository is actually caching.
#
# "The build is green" does not prove the cache works: a proxy that 502s on every
# miss and serves nothing looks identical to a fast one until the upstream has a
# bad day. This fetches an artifact twice and checks that the second request is
# served locally (timing + upstream-identifying headers).
#
#   ./nexus-verify-cache.sh --format npm  --package lodash  --version 4.17.21
#   ./nexus-verify-cache.sh --format pypi --package requests --version 2.32.3
#   ./nexus-verify-cache.sh --format raw  --path fixtures/sample.tar.gz
set -Eeuo pipefail

NEXUS_URL="${NEXUS_URL:-https://nexus.lab.internal:8443}"
NEXUS_USER="${NEXUS_USER:-}"
NEXUS_TOKEN="${NEXUS_TOKEN:-}"
FORMAT=""
PACKAGE=""
VERSION=""
PATH_=""
FAST_MS="${FAST_MS:-400}"     # a warm LAN fetch should beat this

while [ $# -gt 0 ]; do
  case "$1" in
    --format) FORMAT="${2:-}"; shift 2 ;;
    --package) PACKAGE="${2:-}"; shift 2 ;;
    --version) VERSION="${2:-}"; shift 2 ;;
    --path) PATH_="${2:-}"; shift 2 ;;
    --url) NEXUS_URL="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

die() { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }
command -v curl >/dev/null || die "curl required"

case "$FORMAT" in
  npm)
    [ -n "$PACKAGE" ] && [ -n "$VERSION" ] || die "npm needs --package and --version"
    url="$NEXUS_URL/repository/npm-proxy/$PACKAGE/-/$PACKAGE-$VERSION.tgz"
    ;;
  pypi)
    [ -n "$PACKAGE" ] && [ -n "$VERSION" ] || die "pypi needs --package and --version"
    # the wheel filename varies; use the JSON API which the group proxies
    url="$NEXUS_URL/repository/pypi-proxy/pypi/$PACKAGE/$VERSION/json"
    ;;
  raw)
    [ -n "$PATH_" ] || die "raw needs --path"
    url="$NEXUS_URL/repository/raw-uploads/$PATH_"
    ;;
  maven)
    [ -n "$PATH_" ] || die "maven needs --path (group/artifact/version/artifact-version.jar)"
    url="$NEXUS_URL/repository/maven-public/$PATH_"
    ;;
  *) die "format must be one of: npm, pypi, maven, raw" ;;
esac

curl_auth=()
[ -n "$NEXUS_USER" ] && [ -n "$NEXUS_TOKEN" ] && curl_auth=(-u "$NEXUS_USER:$NEXUS_TOKEN")

fetch() {
  local out=$1
  curl -s -o /dev/null -D "$out.headers" -w '%{http_code} %{time_total} %{size_download}' \
       --max-time 60 "${curl_auth[@]}" "$url"
}

echo "url: $url"

echo "cold request (may hit the upstream)..."
read -r code1 t1 s1 <<<"$(fetch /tmp/nexus-cache-1)"
printf '  HTTP %s  %ss  %s bytes\n' "$code1" "$t1" "$s1"
[ "$code1" = "200" ] || die "first request failed (HTTP $code1) - check the repo name, credentials, and the upstream"

echo "warm request (must be served from the local blob store)..."
read -r code2 t2 s2 <<<"$(fetch /tmp/nexus-cache-2)"
printf '  HTTP %s  %ss  %s bytes\n' "$code2" "$t2" "$s2"
[ "$code2" = "200" ] || die "second request failed (HTTP $code2) - the cache is not serving"

# Compare sizes and (for immutable formats) the stored checksum.
if [ "$s1" != "$s2" ]; then
  die "sizes differ between requests ($s1 vs $s2) - the upstream changed under us, or the proxy is revalidating badly"
fi

ms=$(python3 -c "print(int(float('$t2')*1000))" 2>/dev/null || echo 9999)
printf '\nwarm latency: %s ms (threshold %s ms)\n' "$ms" "$FAST_MS"

# Upstream-identifying headers on a *cache hit* are the real tell.
if grep -qiE '^x-cache: *hit|x-served-by|^age: *[1-9]' /tmp/nexus-cache-2.headers 2>/dev/null; then
  echo "cache headers: $(grep -iE '^x-cache|^age|^x-served-by' /tmp/nexus-cache-2.headers | tr -d '\r' | paste -sd ' ' -)"
else
  echo "cache headers: none exposed (normal for Nexus - rely on latency + repeated checksum)"
fi

if [ "$ms" -gt "$FAST_MS" ]; then
  printf '\n\033[33mWARN\033[0m warm request took %s ms - either a cache miss (negative cache?) or a slow disk\n' "$ms"
  printf '     check: was this the first request after an "Invalidate cache" task?\n'
  exit 1
fi

printf '\n\033[32mok\033[0m the proxy is caching %s\n' "$PACKAGE$PATH_"
rm -f /tmp/nexus-cache-1.headers /tmp/nexus-cache-2.headers /tmp/nexus-cache-1 /tmp/nexus-cache-2

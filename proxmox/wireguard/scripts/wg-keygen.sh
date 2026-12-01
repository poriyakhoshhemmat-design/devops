#!/usr/bin/env bash
# wg-keygen.sh — create a WireGuard keypair on disk, without leaking the private
# key to the terminal, shell history, or `ps`.
#
#   ./wg-keygen.sh <name> [outdir]     default outdir: /etc/wireguard
#
# Produces:
#   <outdir>/<name>.key   mode 600, the private key (never copy this into git)
#   <outdir>/<name>.pub   mode 644, the public key (paste into peer configs)
set -Eeuo pipefail

name="${1:-}"
outdir="${2:-/etc/wireguard}"

if [ -z "$name" ]; then
  echo "usage: $0 <name> [outdir]" >&2
  exit 2
fi

case "$name" in
  */*|.*) echo "name must be a plain identifier (no slashes, no leading dot)" >&2; exit 2 ;;
esac

command -v wg >/dev/null || { echo "wireguard-tools (wg) not installed" >&2; exit 1; }

umask 077
mkdir -p "$outdir"
priv="$outdir/$name.key"
pub="$outdir/$name.pub"

if [ -e "$priv" ]; then
  echo "refusing to overwrite existing key: $priv" >&2
  echo "rotate deliberately: see runbooks/key-rotation.md" >&2
  exit 1
fi

# `wg genkey` writes to stdout; redirect straight into the file so the key is
# never a shell argument, never in history, never in `ps`.
wg genkey > "$priv"
chmod 600 "$priv"
wg pubkey < "$priv" > "$pub"
chmod 644 "$pub"

printf 'private: %s (mode 600)\n' "$priv"
printf 'public:  %s\n' "$pub"
printf 'public key: %s\n' "$(cat "$pub")"
cat <<'NOTE'

next:
  * peer side:  PrivateKey = <contents of the private file>     (mode 600)
  * other side: PublicKey  = <the public key above>
  * never commit the private key; if it ever touched a terminal, rotate it
NOTE

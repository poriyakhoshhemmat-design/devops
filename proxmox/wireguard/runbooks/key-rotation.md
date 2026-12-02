# Runbook — key rotation

**Scope:** rotating a WireGuard key without breaking the tunnel longer than a
handshake. Two scopes exist: **one peer** (routine, invisible) and **the hub**
(every peer must change).

## A. Routine peer rotation (yearly, or when a device is replaced)

Tunnel impact: that peer only, for ~1 rekey window (up to 2 minutes).

```bash
# 1. new keypair on the device (never on the server, for a device you hold)
./scripts/wg-keygen.sh laptop-poriya-2027 /etc/wireguard
#    -> /etc/wireguard/laptop-poriya-2027.key (600) + .pub

# 2. server: replace the peer's PublicKey, keep its AllowedIPs
#    (edit configs/hub.conf or /etc/wireguard/wg0.conf)
#    PublicKey = <new public key from step 1>

# 3. apply without dropping other peers
wg syncconf wg0 <(wg-quick strip wg0)

# 4. device: point its config at the new private key, then
systemctl restart wg-quick@wg0      # or toggle the app

# 5. verify
./scripts/wg-status.sh              # handshake age resets, verdict ok
```

Order matters: **new key on the peer, then the server**. If you do it the other
way, the device keeps trying the old key and the server rejects every handshake —
which looks identical to "the tunnel is down".

## B. Hub key rotation (planned, rare)

A hub key change is visible to every peer. Do it in a window, with the old config
kept on disk for rollback.

```bash
# 0. rollback artifacts first
sudo cp /etc/wireguard/wg0.conf /etc/wireguard/wg0.conf.bak.$(date +%F)
sudo wg show > /tmp/wg-before.txt

# 1. new hub keypair
./scripts/wg-keygen.sh hub-2027 /etc/wireguard

# 2. hub: PrivateKey = new; every peer block keeps its own key
sudo install -m 600 /etc/wireguard/wg0.conf.new /etc/wireguard/wg0.conf
sudo systemctl restart wg-quick@wg0

# 3. distribute the new hub PUBLIC key to every peer, one at a time,
#    verifying each peer is back before touching the next
for peer in <list>; do
  echo "updating $peer"; read -r -p "verify peer is back, enter to continue" _
  ./scripts/wg-status.sh
done
```

If more than two peers exist, this is the moment to reconsider a controller
(Headscale/Tailscale) — see `../docs/04-operations.md`.

## C. Suspected compromise

Do not rotate politely. Go to `peer-compromise.md`; it includes revoking first and
rotating second, because a live attacker with a valid key can re-handshake faster
than you can send emails.

## Checklist before you start

- [ ] You know **which** key is which: `wg pubkey < /etc/wireguard/x.key` proves
      a private key's public counterpart before it goes into a config.
- [ ] Access to the far side does not depend on the tunnel you are breaking
      (physical console, BMC, or a second path).
- [ ] Other peers are either unaffected (scope A) or explicitly scheduled (scope B).
- [ ] New keys are mode 600 and not in git (`.././scripts/wg-audit.sh` checks).
- [ ] Old keys are shredded after a successful window: `shred -u <old>.key`.

## After the window

```bash
./scripts/wg-status.sh           # every peer handshaking
./scripts/wg-audit.sh            # no placeholders left, no default routes
# and remove the retired peer blocks entirely - a stale public key is a standing credential
```

Record in the change log: date, scope, who verified each peer, and the one thing
that took longer than expected (it is always DNS or `wg-quick strip`).

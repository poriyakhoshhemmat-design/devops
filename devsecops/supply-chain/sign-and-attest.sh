#!/usr/bin/env bash
# sign-and-attest.sh — SBOM, sign, attest, and verify one image.
#
#   ./sign-and-attest.sh sign   ghcr.io/example/shop-api@sha256:...
#   ./sign-and-attest.sh verify ghcr.io/example/shop-api@sha256:...
#   ./sign-and-attest.sh sign   ghcr.io/example/shop-api@sha256:... --offline   # SBOM only
#
# Why a script: the four steps (SBOM → sign → attest → verify) are one atomic idea, and
# doing them by hand is how "we sign our images" becomes "we sign some of them".
#
# Keyless signing needs an OIDC token: GitLab/GitHub Actions provide it to the job
# automatically (COSIGN_EXPERIMENTAL is no longer needed on cosign v2).
#
# Env: COSIGN (binary), SYFT (binary), OUT (artefact dir), COSIGN_IDENTITY_REGEXP,
#      COSIGN_OIDC_ISSUER (defaults for verify).
set -Eeuo pipefail

COSIGN="${COSIGN:-cosign}"
SYFT="${SYFT:-syft}"
OUT="${OUT:-.}"
ACTION="${1:-}"
IMAGE="${2:-}"
OFFLINE=0
[ "${3:-}" = "--offline" ] && OFFLINE=1

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarn\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

case "$ACTION" in
  sign|verify) ;;
  -h|--help|"") usage ;;
  *) die "unknown action: $ACTION (sign|verify)" 2 ;;
esac
[ -n "$IMAGE" ] || die "image reference required (prefer repo@sha256:...)" 2

# A tag is not an artefact: signing a tag signs whatever it points at today.
case "$IMAGE" in
  *@sha256:*) : ;;
  *) warn "signing/verifying a TAG - the digest is what the signature covers";;
esac

mkdir -p "$OUT"

# --- SBOM ---------------------------------------------------------------------
sbom() {
  local file="$OUT/sbom.cdx.json"
  if ! command -v "$SYFT" >/dev/null 2>&1; then
    warn "syft not installed - skipping SBOM (install: https://github.com/anchore/syft)"
    return 0
  fi
  log "generating CycloneDX SBOM -> $file"
  "$SYFT" "registry:$IMAGE" -o "cyclonedx-json=$file" >/dev/null
  python3 - "$file" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit("SBOM is not valid JSON")
comps = d.get("components") or []
print("  ok   %d component(s), specVersion %s" % (len(comps), d.get("specVersion", "?")))
if not comps:
    sys.exit("SBOM has no components - the image may be a scratch/distroless build")
PY
}

# --- sign + attest --------------------------------------------------------------
sign() {
  sbom
  command -v "$COSIGN" >/dev/null 2>&1 || die "cosign not installed" 2

  log "signing $IMAGE (keyless)"
  if [ "$OFFLINE" -eq 1 ] || [ -z "${CI:-}" ]; then
    # No OIDC token outside CI: a real sign would open a browser. Say so instead of
    # half-doing it - an unsigned image that looks signed is worse than neither.
    warn "no CI OIDC token detected - printing the sign/attest commands instead"
    printf '    cosign sign --yes %s\n' "$IMAGE"
    printf '    cosign attest --yes --predicate %s/sbom.cdx.json --type cyclonedx %s\n' "$OUT" "$IMAGE"
    return 0
  fi

  "$COSIGN" sign --yes "$IMAGE"
  if [ -f "$OUT/sbom.cdx.json" ]; then
    log "attesting provenance with the SBOM"
    "$COSIGN" attest --yes --predicate "$OUT/sbom.cdx.json" --type cyclonedx "$IMAGE"
    ok "signed + attested"
  else
    ok "signed (no SBOM to attest)"
  fi
}

# --- verify ---------------------------------------------------------------------
verify() {
  command -v "$COSIGN" >/dev/null 2>&1 || die "cosign not installed" 2
  [ -n "${COSIGN_IDENTITY_REGEXP:-}" ] || die "COSIGN_IDENTITY_REGEXP is required: a signature from ANYONE is not a verification" 2
  local issuer="${COSIGN_OIDC_ISSUER:-https://gitlab.com}"

  log "verifying signature (identity: $COSIGN_IDENTITY_REGEXP, issuer: $issuer)"
  "$COSIGN" verify "$IMAGE" \
    --certificate-identity-regexp "$COSIGN_IDENTITY_REGEXP" \
    --certificate-oidc-issuer "$issuer" >/dev/null \
    || die "signature verification failed - this image was not built by the expected pipeline"

  log "verifying the attestation (the SBOM is signed too)"
  "$COSIGN" verify-attestation "$IMAGE" --type cyclonedx \
    --certificate-identity-regexp "$COSIGN_IDENTITY_REGEXP" \
    --certificate-oidc-issuer "$issuer" >/dev/null \
    && ok "attestation verified" \
    || warn "no cyclonedx attestation found (signed without --predicate?)"

  ok "verified: $IMAGE"
}

case "$ACTION" in
  sign)   sign ;;
  verify) verify ;;
esac

cat <<EOF

next:
  - keep the SBOM: it is the artefact that answers "are we affected" later
  - the same check must run at admission: devsecops/policy/kyverno-policies.yaml
    (verifyImages with the same identity + issuer; anything less is decorative)
EOF

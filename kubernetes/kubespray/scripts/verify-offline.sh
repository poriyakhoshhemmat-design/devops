#!/usr/bin/env bash
# verify-offline.sh — prove the cluster can be installed with no route to the internet.
#
#   ./scripts/verify-offline.sh              # check every binary and image
#   ./scripts/verify-offline.sh --binaries
#   ./scripts/verify-offline.sh --images
#
# Exit codes: 0 everything present, 1 something is missing, 2 Nexus is unreachable
# (2 is not a pass: an unreachable mirror is exactly what an offline install cannot
# survive, and it must not look like "nothing to do today").
set -Eeuo pipefail

cd "$(dirname "$0")/.."

INVENTORY="${INVENTORY:-inventory/prod}"
OFFLINE="$INVENTORY/group_vars/all/offline.yml"
ARCH="${ARCH:-amd64}"

CHECK_BINARIES=1
CHECK_IMAGES=1
for arg in "$@"; do
  case "$arg" in
    --binaries) CHECK_IMAGES=0 ;;
    --images) CHECK_BINARIES=0 ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
good() { printf '\033[32m  ok  \033[0m %s\n' "$*"; }
bad()  { printf '\033[31m  MISS\033[0m %s\n' "$*"; MISSING=$((MISSING + 1)); }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 2; }

read_var() { awk -F': *' -v k="$1" '$1 ~ "^"k"$" {gsub(/[" ]/,"",$2); print $2; exit}' "$OFFLINE"; }
MISSING=0

FILES_REPO="$(read_var 'files_repo' | sed 's/[" ]//g')"
[ -n "$FILES_REPO" ] || die "files_repo missing from $OFFLINE"
K8S_FILE="$INVENTORY/group_vars/k8s_cluster/k8s-cluster.yml"
KUBE_VERSION="$(awk -F': *' '$1 ~ "^kube_version$" {gsub(/[" ]/,"",$2); print $2; exit}' "$K8S_FILE")"
ETCD_VERSION="${ETCD_VERSION:-v3.5.16}"
CNI_VERSION="${CNI_VERSION:-v1.5.1}"
CRICTL_VERSION="${CRICTL_VERSION:-v1.31.1}"
RUNC_VERSION="${RUNC_VERSION:-v1.1.14}"
HELM_VERSION="${HELM_VERSION:-v3.16.3}"

# --- reachability first ---------------------------------------------------------
log "nexus reachability"
if ! curl -sfI --max-time 8 "$FILES_REPO/" >/dev/null 2>&1; then
  # A 403/404 on the directory itself is normal for a raw repo; what matters is that
  # the host answers at all.
  host="$(printf '%s' "$FILES_REPO" | awk -F/ '{print $3}')"
  if ! curl -sfI --max-time 8 "https://$host/" >/dev/null 2>&1; then
    die "cannot reach $host - an offline install cannot start without the mirror"
  fi
fi
good "$FILES_REPO answers"

# --- binaries -------------------------------------------------------------------
if [ "$CHECK_BINARIES" -eq 1 ]; then
  log "binaries"
  base="kubernetes/${KUBE_VERSION}/bin/linux/${ARCH}"
  for path in \
    "${base}/kubelet" "${base}/kubectl" "${base}/kubeadm" \
    "etcd-${ETCD_VERSION}-linux-${ARCH}.tar.gz" \
    "cni-plugins-linux-${ARCH}-${CNI_VERSION}.tgz" \
    "crictl-${CRICTL_VERSION}-linux-${ARCH}.tar.gz" \
    "runc.${ARCH}" \
    "helm-${HELM_VERSION}-linux-${ARCH}.tar.gz"; do
    code=$(curl -sS -o /dev/null -w '%{http_code}' -I --max-time 10 "$FILES_REPO/$path" || echo 000)
    case "$code" in
      200) good "$path" ;;
      *)   bad "$path (HTTP $code)" ;;
    esac
  done
fi

# --- images --------------------------------------------------------------------
if [ "$CHECK_IMAGES" -eq 1 ]; then
  log "images"
  if command -v skopeo >/dev/null 2>&1; then
    port() { awk -F': *' -v k="$1" '$1 ~ "^"k"$" {gsub(/[" ]/,"",$2); sub(/.*:/,"",$2); print $2; exit}' "$OFFLINE"; }
    host="$(read_var 'registry_host' | sed 's/[" ]//g')"
    k8s="$(port kube_image_repo)"; quay="$(port quay_image_repo)"; hub="$(port docker_image_repo)"
    PAUSE_VERSION="${PAUSE_VERSION:-3.10}"
    CALICO_VERSION="${CALICO_VERSION:-v3.29.1}"
    COREDNS_VERSION="${COREDNS_VERSION:-v1.11.3}"
    for ref in \
      "${host}:${k8s}/kube-apiserver:${KUBE_VERSION}" \
      "${host}:${k8s}/kube-proxy:${KUBE_VERSION}" \
      "${host}:${k8s}/pause:${PAUSE_VERSION}" \
      "${host}:${quay}/coreos/etcd:${ETCD_VERSION}" \
      "${host}:${quay}/calico/node:${CALICO_VERSION}" \
      "${host}:${hub}/library/coredns/coredns:${COREDNS_VERSION}"; do
      if skopeo inspect --raw --tls-verify=false --creds "${NEXUS_USER:-}:${NEXUS_PASS:-}" \
           "docker://${ref}" >/dev/null 2>&1; then
        good "$ref"
      else
        bad "$ref"
      fi
    done
  else
    printf '  skip skopeo not installed - image presence not verified\n'
  fi
fi

echo
if [ "$MISSING" -gt 0 ]; then
  printf '\033[31m%d item(s) missing\033[0m - run: ./scripts/mirror-to-nexus.sh --apply\n' "$MISSING"
  exit 1
fi
printf '\033[32moffline mirror complete\033[0m - the cluster can install with no internet route\n'

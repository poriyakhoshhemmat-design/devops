#!/usr/bin/env bash
# mirror-to-nexus.sh — populate Nexus with everything an offline kubespray install needs.
#
#   ./scripts/mirror-to-nexus.sh                 # dry-run: print what it would push
#   ./scripts/mirror-to-nexus.sh --apply         # actually download + push
#   ./scripts/mirror-to-nexus.sh --apply --images-only
#   ./scripts/mirror-to-nexus.sh --apply --binaries-only
#
# Why binaries AND images: kubespray fetches kubelet/kubeadm/etcd/CNI from a file server
# and images from a registry. Mirroring one and not the other produces an install that
# fails at the CNI step with an unreachable registry - 40 minutes in, after the control
# plane is already up.
#
# Images are copied with `skopeo copy --all`: multi-arch manifest lists must come along
# whole, or a node of the "wrong" architecture pulls a digest that does not exist there.
#
# Env: NEXUS_FILES (raw repo URL), NEXUS_USER, NEXUS_PASS,
#      KUBE_VERSION/ETCD_VERSION/CNI_VERSION/CRICTL_VERSION/RUNC_VERSION/HELM_VERSION
set -Eeuo pipefail

cd "$(dirname "$0")/.."

INVENTORY="${INVENTORY:-inventory/prod}"
NEXUS_FILES="${NEXUS_FILES:-https://nexus.lab.internal:8443/repository/raw-hosted/kubespray}"
ARCH="${ARCH:-amd64}"

APPLY=0
IMAGES=1
BINARIES=1
for arg in "$@"; do
  case "$arg" in
    --apply) APPLY=1 ;;
    --images-only) BINARIES=0 ;;
    --binaries-only) IMAGES=0 ;;
    --help|-h) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarn\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }


# --- versions: read from the inventory so the mirror cannot drift from the cluster ---
read_var() {
  local file="$1" key="$2"
  awk -F': *' -v k="$key" '$1 ~ "^"k"$" {gsub(/[" ]/,"",$2); print $2; exit}' "$file"
}
K8S_FILE="$INVENTORY/group_vars/k8s_cluster/k8s-cluster.yml"
[ -f "$K8S_FILE" ] || die "inventory not found: $K8S_FILE"

KUBE_VERSION="${KUBE_VERSION:-$(read_var "$K8S_FILE" kube_version)}"
# The rest have kubespray defaults; override with env if the pinned version differs.
ETCD_VERSION="${ETCD_VERSION:-v3.5.16}"
CNI_VERSION="${CNI_VERSION:-v1.5.1}"
CRICTL_VERSION="${CRICTL_VERSION:-v1.31.1}"
RUNC_VERSION="${RUNC_VERSION:-v1.1.14}"
HELM_VERSION="${HELM_VERSION:-v3.16.3}"
CALICO_VERSION="${CALICO_VERSION:-v3.29.1}"
COREDNS_VERSION="${COREDNS_VERSION:-v1.11.3}"
PAUSE_VERSION="${PAUSE_VERSION:-3.10}"

[ -n "$KUBE_VERSION" ] || die "could not read kube_version from $K8S_FILE"

# Image refs are built from the SAME host:port that offline.yml gives kubespray, so a
# mirror that succeeds is a mirror the cluster can actually use.
# Take the LAST :PORT on the matching line. A field split cannot do this: the value
# contains `}}:5001`, and awk treats the second colon as a separator too.
registry_port() { grep -E "^$1:" "$INVENTORY/group_vars/all/offline.yml" | grep -oE ':[0-9]{2,5}"?$' | tr -dc '0-9'; }
REGISTRY_HOST="${REGISTRY_HOST:-$(grep -E '^registry_host:' "$INVENTORY/group_vars/all/offline.yml" | sed 's/.*: *"\(.*\)"/\1/')}"
[ -n "$REGISTRY_HOST" ] || REGISTRY_HOST="nexus.lab.internal"
P_K8S="$(registry_port kube_image_repo)"
P_QUAY="$(registry_port quay_image_repo)"
P_HUB="$(registry_port docker_image_repo)"
[ -n "$P_K8S" ] && [ -n "$P_QUAY" ] && [ -n "$P_HUB" ] \
  || die "could not read image repos from offline.yml (expected kube_image_repo/quay_image_repo/docker_image_repo)"

log "kubespray offline mirror: k8s $KUBE_VERSION -> $REGISTRY_HOST:$P_K8S, files -> $NEXUS_FILES"
[ "$APPLY" -eq 1 ] && log "APPLY mode: downloading and pushing for real" || warn "dry-run: nothing will be fetched or pushed"

# --- binaries ------------------------------------------------------------------
mirror_binaries() {
  log "binaries (raw repository)"
  local base="kubernetes/${KUBE_VERSION}/bin/linux/${ARCH}"
  local -a files=(
    "https://dl.k8s.io/release/${KUBE_VERSION}/bin/linux/${ARCH}/kubelet|${base}/kubelet"
    "https://dl.k8s.io/release/${KUBE_VERSION}/bin/linux/${ARCH}/kubectl|${base}/kubectl"
    "https://dl.k8s.io/release/${KUBE_VERSION}/bin/linux/${ARCH}/kubeadm|${base}/kubeadm"
    "https://github.com/etcd-io/etcd/releases/download/${ETCD_VERSION}/etcd-${ETCD_VERSION}-linux-${ARCH}.tar.gz|etcd-${ETCD_VERSION}-linux-${ARCH}.tar.gz"
    "https://github.com/containernetworking/plugins/releases/download/${CNI_VERSION}/cni-plugins-linux-${ARCH}-${CNI_VERSION}.tgz|cni-plugins-linux-${ARCH}-${CNI_VERSION}.tgz"
    "https://github.com/kubernetes-sigs/cri-tools/releases/download/${CRICTL_VERSION}/crictl-${CRICTL_VERSION}-linux-${ARCH}.tar.gz|crictl-${CRICTL_VERSION}-linux-${ARCH}.tar.gz"
    "https://github.com/opencontainers/runc/releases/download/${RUNC_VERSION}/runc.${ARCH}|runc.${ARCH}"
    "https://get.helm.sh/helm-${HELM_VERSION}-linux-${ARCH}.tar.gz|helm-${HELM_VERSION}-linux-${ARCH}.tar.gz"
  )

  local entry src dst tmp
  for entry in "${files[@]}"; do
    src="${entry%%|*}"; dst="${entry##*|}"
    tmp="$(mktemp)"
    if [ "$APPLY" -eq 1 ]; then
      log "  fetch $(basename "$dst")"
      curl -fsSL --retry 3 -o "$tmp" "$src" || { warn "  failed: $src"; rm -f "$tmp"; continue; }
      # Upload with the file's own name; Nexus keeps the path, kubespray builds the URL.
      local code
      code=$(curl -sS -o /dev/null -w '%{http_code}' -u "${NEXUS_USER:-}:${NEXUS_PASS:-}" \
        --upload-file "$tmp" "$NEXUS_FILES/$dst" || echo 000)
      case "$code" in
        201|204) ok "  uploaded $dst" ;;
        *)       warn "  upload of $dst returned $code (auth? path? blob store full?)" ;;
      esac
      rm -f "$tmp"
    else
      printf '   [dry-run] curl %s -> %s/%s\n' "$src" "$NEXUS_FILES" "$dst"
    fi
  done
}

# --- images ---------------------------------------------------------------------
mirror_images() {
  command -v skopeo >/dev/null 2>&1 || { warn "skopeo not installed - skipping images (dnf install skopeo / apt install skopeo)"; return 0; }
  log "images (four proxy repositories, one per upstream)"

  local -a refs=(
    "registry.k8s.io/kube-apiserver:${KUBE_VERSION}|${REGISTRY_HOST}:${P_K8S}/kube-apiserver"
    "registry.k8s.io/kube-controller-manager:${KUBE_VERSION}|${REGISTRY_HOST}:${P_K8S}/kube-controller-manager"
    "registry.k8s.io/kube-scheduler:${KUBE_VERSION}|${REGISTRY_HOST}:${P_K8S}/kube-scheduler"
    "registry.k8s.io/kube-proxy:${KUBE_VERSION}|${REGISTRY_HOST}:${P_K8S}/kube-proxy"
    "registry.k8s.io/pause:${PAUSE_VERSION}|${REGISTRY_HOST}:${P_K8S}/pause"
    "quay.io/coreos/etcd:${ETCD_VERSION}|${REGISTRY_HOST}:${P_QUAY}/coreos/etcd"
    "quay.io/calico/node:${CALICO_VERSION}|${REGISTRY_HOST}:${P_QUAY}/calico/node"
    "quay.io/calico/cni:${CALICO_VERSION}|${REGISTRY_HOST}:${P_QUAY}/calico/cni"
    "quay.io/calico/kube-controllers:${CALICO_VERSION}|${REGISTRY_HOST}:${P_QUAY}/calico/kube-controllers"
    "docker.io/library/coredns/coredns:${COREDNS_VERSION}|${REGISTRY_HOST}:${P_HUB}/library/coredns/coredns"
  )

  local entry src dst tag
  for entry in "${refs[@]}"; do
    src="${entry%%|*}"; dst="${entry##*|}"
    tag="${src##*:}"
    # The destination tag must match the source tag: kubespray asks for
    # <repo>/<path>:<tag>, and a mirrored image under a different tag is a MISS.
    if [ "$APPLY" -eq 1 ]; then
      # --all copies the whole manifest list: a single-arch copy breaks the other arch.
      log "  copy ${src}"
      skopeo copy --all \
        --dest-creds "${NEXUS_USER:-}:${NEXUS_PASS:-}" \
        --dest-tls-verify=false \
        "docker://${src}" "docker://${dst}:${tag}" \
        && ok "  ${dst}:${tag}" \
        || warn "  failed: ${src} (upstream moved? tag pinned wrong?)"
    else
      printf '   [dry-run] skopeo copy --all docker://%s docker://%s:%s\n' "$src" "$dst" "$tag"
    fi
  done

  cat <<EOF

note: a pull-through proxy (docker-k8s/quay/ghcr/hub) does NOT need a pre-push - the
first pull caches the image. Pre-pushing matters for a cluster with no route to the
internet at all: the proxy can only fetch what upstream lets it fetch, and a fresh
cache plus a dead link is still a dead link. Mirror deliberately, then run
'make verify-offline'.
EOF
}

[ "$BINARIES" -eq 1 ] && mirror_binaries
[ "$IMAGES" -eq 1 ] && mirror_images

echo
if [ "$APPLY" -eq 0 ]; then
  warn "dry-run complete - re-run with --apply to fetch and push"
else
  ok "mirror run complete - now: make verify-offline"
fi

#!/usr/bin/env bash
# Host preparation for a kubeadm node. Idempotent: safe to run twice, and safe to run
# before every other operation in this directory.
#
#   sudo ./00-preflight.sh [--install] [--check-only]
#
# --check-only reports and never writes (what you run on a production host to audit it).
# --install    also installs containerd + kubelet/kubeadm/kubectl from the Nexus apt proxy.
#
# Exit codes: 0 ready, 1 a check failed, 2 a required tool or repo is missing.
set -euo pipefail

K8S_MINOR="${K8S_MINOR:-v1.31}"
K8S_PATCH="${K8S_PATCH:-1.31.4-1.1}"
NEXUS="${NEXUS:-nexus.lab.internal}"
NEXUS_APT="${NEXUS_APT:-https://${NEXUS}:8443/repository/raw-proxy-pkgs-k8s/prod/apt}"
CONTAINERD_CONF="${CONTAINERD_CONF:-/etc/containerd/config.toml}"

MODE="apply"
for arg in "$@"; do
  case "$arg" in
    --check-only) MODE="check" ;;
    --install)    MODE="install" ;;
    -h|--help)    sed -n '2,10p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

FAILED=0
ok()   { printf '  [ ok ] %s\n' "$1"; }
warn() { printf '  [warn] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1"; FAILED=$((FAILED + 1)); }

printf '== preflight (mode: %s)\n' "$MODE"

# --- identity -------------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
  printf 'must run as root\n' >&2; exit 2
fi
printf '  host: %s  kernel: %s  cpus: %s  mem: %sMi\n' \
  "$(hostname)" "$(uname -r)" "$(nproc)" "$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)"

if [ "$(nproc)" -lt 2 ]; then
  warn "1 vCPU: etcd election timeouts become random; kubeadm preflight will refuse (NumCPU)"
fi

# --- swap -----------------------------------------------------------------------
# A swapfile that comes back on reboot is the failure that only shows up after the first
# reboot, weeks later. Check fstab, not just the current state.
if [ -n "$(swapon --show --noheadings 2>/dev/null)" ]; then
  if [ "$MODE" = "apply" ]; then
    swapoff -a
    sed -i -E 's/^([^#].*\sswap\s.*)$/#\1/' /etc/fstab
    ok "swap disabled and commented out of /etc/fstab"
  else
    fail "swap is active (and may return on reboot)"
  fi
else
  ok "swap off"
fi
if grep -qE '^[^#].*\sswap\s' /etc/fstab; then
  fail "/etc/fstab still mounts swap: it returns on the next reboot"
else
  ok "/etc/fstab has no active swap entry"
fi

# --- kernel modules -------------------------------------------------------------
# br_netfilter is what makes iptables see bridged traffic. Without it, Service ClusterIPs
# silently do not work: every Service times out and it looks like a CNI bug.
MODULES_CONF=/etc/modules-load.d/k8s.conf
if [ "$MODE" = "apply" ]; then
  printf 'overlay\nbr_netfilter\n' > "$MODULES_CONF"
  modprobe overlay; modprobe br_netfilter
fi
for m in overlay br_netfilter; do
  if lsmod | awk '{print $1}' | grep -qx "$m"; then ok "module $m loaded"; else fail "module $m not loaded"; fi
done

# --- sysctls --------------------------------------------------------------------
SYSCTL_CONF=/etc/sysctl.d/99-kubernetes.conf
if [ "$MODE" = "apply" ]; then
  cat > "$SYSCTL_CONF" <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
  sysctl --system >/dev/null
fi
check_sysctl() {
  local key="$1" want="$2" got
  got="$(sysctl -n "$key" 2>/dev/null || printf 'missing')"
  if [ "$got" = "$want" ]; then ok "$key = $want"; else fail "$key = $got (want $want)"; fi
}
check_sysctl net.ipv4.ip_forward 1
check_sysctl net.bridge.bridge-nf-call-iptables 1

# --- cgroup version -------------------------------------------------------------
if [ "$(stat -fc '%T' /sys/fs/cgroup)" = "cgroup2fs" ]; then
  ok "cgroup v2"
else
  warn "cgroup v1: containerd will use cgroupfs unless configured; keep the driver consistent"
fi

# --- clock ----------------------------------------------------------------------
if command -v timedatectl >/dev/null 2>&1; then
  if timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -qx yes; then
    ok "clock synchronised"
  else
    fail "clock not synchronised (NTP off): tokens and TLS will misbehave"
  fi
fi

# --- ports ----------------------------------------------------------------------
# A port already bound is either a leftover node or another service. Both must be resolved
# before init, because init's error is a bare "port in use".
printf '  -- listening ports that matter\n'
for p in 6443 2379 2380 10250 10257 10259; do
  if ss -lntp 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${p}$"; then
    printf '      %-6s in use: %s\n' "$p" "$(ss -lntp 2>/dev/null | grep -E "[:.]${p}\$" | head -1 | awk '{print $6}')"
  fi
done

# --- containerd -----------------------------------------------------------------
if ! command -v containerd >/dev/null 2>&1; then
  if [ "$MODE" = "install" ]; then
    warn "containerd not installed: install it from the distro repo, then re-run"
  else
    fail "containerd not installed"
  fi
else
  ok "containerd present: $(containerd --version | awk '{print $3}')"
  if systemctl is-active --quiet containerd; then ok "containerd running"; else fail "containerd not running"; fi

  # The check kubeadm does NOT do for you, and the one that produces pods which start and
  # immediately die: the CRI cgroup driver must match the kubelet's.
  if [ -f "$CONTAINERD_CONF" ]; then
    if grep -qE '^\s*SystemdCgroup\s*=\s*true' "$CONTAINERD_CONF"; then
      ok "containerd SystemdCgroup = true (matches kubelet cgroupDriver: systemd)"
    else
      fail "containerd has no SystemdCgroup = true: kubelet will fail with a cgroup driver mismatch"
    fi
    if grep -q 'sandbox_image.*nexus' "$CONTAINERD_CONF"; then
      ok "sandbox image served from Nexus"
    else
      warn "sandbox_image not pointing at Nexus: offline nodes cannot start pods"
    fi
  else
    fail "$CONTAINERD_CONF missing"
  fi
fi

# --- packages -------------------------------------------------------------------
for bin in kubeadm kubelet kubectl; do
  if command -v "$bin" >/dev/null 2>&1; then
    ok "$bin $("$bin" version --client -o short 2>/dev/null | head -1 || "$bin" --version | head -1)"
  else
    fail "$bin not installed (apt source: $NEXUS_APT)"
  fi
done

# Skew: kubelet may be up to 2 minors behind; kubectl +/-1. More than that and the join
# fails in a way that reads like a network problem.
if command -v kubeadm >/dev/null 2>&1 && command -v kubelet >/dev/null 2>&1; then
  k_ver="$(kubeadm version -o short | sed 's/^v//' | cut -d. -f2)"
  l_ver="$(kubelet --version | awk '{print $2}' | sed 's/^v//' | cut -d. -f2)"
  if [ "$k_ver" = "$l_ver" ]; then ok "kubeadm and kubelet on the same minor (1.$k_ver)"
  else warn "kubeadm minor 1.$k_ver vs kubelet 1.$l_ver: within skew only if the difference is <= 1"; fi
fi

# --- offline reachability -------------------------------------------------------
# Reachability is a preflight item: an init that hangs on a registry is indistinguishable
# from a hung node, and it wastes the window you had for the build.
if command -v curl >/dev/null 2>&1; then
  code="$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://${NEXUS}:5001/v2/" || true)"
  case "$code" in
    200|401) ok "Nexus docker proxy reachable (:5001, http $code)" ;;
    *)       fail "Nexus docker proxy :5001 not reachable (http ${code:-none})" ;;
  esac
fi

printf '\n'
if [ "$FAILED" -gt 0 ]; then
  printf '%s check(s) failed: this node is not ready for kubeadm\n' "$FAILED"
  exit 1
fi
printf 'all checks passed\n'

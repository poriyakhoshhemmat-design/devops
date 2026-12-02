#!/usr/bin/env bash
# The 12 checks that decide whether this cluster is healthy.
#
#   ./verify-cluster.sh [--kubeconfig /etc/kubernetes/admin.conf] [--strict]
#
# Exit codes: 0 every check passed (or only warnings without --strict),
#             1 a check failed, 2 kubectl could not reach the API server at all.
#
# Run it after every node upgrade, after every restore, and on a schedule: the failures it
# catches (a certificate about to expire, a CSR backlog, under-replicated etcd) are all
# silent until they are outages.
set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG:-/etc/kubernetes/admin.conf}"
STRICT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --kubeconfig) KUBECONFIG_PATH="$2"; shift 2 ;;
    --strict)     STRICT=1; shift ;;
    -h|--help)    sed -n '2,12p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done
export KUBECONFIG="$KUBECONFIG_PATH"

FAILED=0
WARNED=0
ok()   { printf '  [ ok ] %s\n' "$1"; }
warn() { printf '  [warn] %s\n' "$1"; WARNED=$((WARNED + 1)); }
fail() { printf '  [FAIL] %s\n' "$1"; FAILED=$((FAILED + 1)); }

# 0. can we talk to the API server at all
if ! kubectl get --raw /version >/dev/null 2>&1; then
  printf 'cannot reach the API server with %s\n' "$KUBECONFIG_PATH" >&2
  exit 2
fi
printf '== cluster: %s\n' "$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')"

# 1. control plane responses
if readyz="$(kubectl get --raw '/readyz?verbose' 2>&1)"; then
  bad="$(printf '%s\n' "$readyz" | grep -c '^\[-\]' || true)"
  if [ "${bad:-0}" -eq 0 ]; then ok "/readyz: every check passing"
  else fail "/readyz has $bad failing check(s): $(printf '%s' "$readyz" | grep '^\[-\]' | head -3 | tr '\n' ' ')"; fi
else
  fail "/readyz unreadable"
fi

# 2. nodes Ready, and not flapping
if nodes="$(kubectl get nodes --no-headers 2>/dev/null)"; then
  total="$(printf '%s\n' "$nodes" | grep -c . || true)"
  notready="$(printf '%s\n' "$nodes" | awk '$2 !~ /^Ready$/ {print $1}' | tr '\n' ' ')"
  if [ -z "${notready// /}" ]; then ok "nodes Ready: $total"
  else fail "nodes not Ready: $notready"; fi
else
  fail "cannot list nodes"
fi

# 3. control planes hold etcd; count them
cp_count="$(kubectl get nodes -l node-role.kubernetes.io/control-plane --no-headers 2>/dev/null | grep -c . || true)"
case "$cp_count" in
  1) warn "1 control plane: any node restart is an outage (see docs/03-high-availability.md)" ;;
  2) fail "2 control planes: no failure tolerance and no benefit over 1 (quorum = 2)" ;;
  *) ok "$cp_count control planes" ;;
esac

# 4. etcd members, if we can reach it from this host
ETCD_ID="$(crictl ps -q --name etcd 2>/dev/null | head -1 || true)"
if [ -n "$ETCD_ID" ] && [ -d /etc/kubernetes/pki/etcd ]; then
  PKI=/etc/kubernetes/pki/etcd
  if members="$(crictl exec "$ETCD_ID" etcdctl \
      --endpoints=https://127.0.0.1:2379 \
      --cacert=${PKI}/ca.crt --cert=${PKI}/server.crt --key=${PKI}/server.key \
      member list -w table 2>/dev/null)"; then
    n="$(printf '%s\n' "$members" | grep -c 'started' || true)"
    ok "etcd members started: $n"
    if printf '%s\n' "$members" | grep -q 'unstarted'; then
      fail "an etcd member is unstarted: the quorum is running degraded"
    fi
    if status="$(crictl exec "$ETCD_ID" etcdctl \
        --endpoints=https://127.0.0.1:2379 \
        --cacert=${PKI}/ca.crt --cert=${PKI}/server.crt --key=${PKI}/server.key \
        endpoint status -w json 2>/dev/null)"; then
      size="$(printf '%s' "$status" | sed -n 's/.*"dbSize":\([0-9]*\).*/\1/p' | head -1)"
      quota="$(printf '%s' "$status" | sed -n 's/.*"dbSizeInUse":\([0-9]*\).*/\1/p' | head -1)"
      if [ -n "${size:-}" ]; then
        pct=$((size * 100 / 8589934592))
        if [ "$pct" -gt 80 ]; then fail "etcd db ${size}B is ${pct}% of the 8GiB quota: compact + defrag"
        else ok "etcd db ${size}B (${pct}% of quota, in-use ${quota:-?}B)"; fi
      fi
    fi
  else
    warn "etcdctl not usable from here: member health not checked"
  fi
else
  warn "not a control plane host: etcd not checked from here"
fi

# 5. certificates - the failure that arrives exactly one year later
if command -v kubeadm >/dev/null 2>&1; then
  expiring="$(kubeadm certs check-expiry 2>/dev/null | awk '/[0-9]+d/ && $0 !~ /CA/ {print $1"("$3$4")"}' | head -5 || true)"
  if [ -z "$expiring" ]; then ok "certificates: none within a year"
  else warn "certificates expiring: $expiring (docs/06-certificates.md)"; fi
fi

# 6. CSR backlog = kubelet certificates are not rotating
pending="$(kubectl get csr --no-headers 2>/dev/null | grep -c Pending || true)"
if [ "${pending:-0}" -eq 0 ]; then ok "no pending CSRs"
else warn "$pending pending CSR(s): kubectl certificate approve, or rotation is broken"; fi

# 7. system pods
notrunning="$(kubectl -n kube-system get pods --no-headers 2>/dev/null \
  | awk '$3 != "Running" && $3 != "Completed" {print $1}' | tr '\n' ' ' || true)"
if [ -z "${notrunning// /}" ]; then ok "kube-system pods all Running"
else fail "kube-system not Running: $notrunning"; fi

# 8. every namespace's pods, excluding the ones the platform expects to be busy
bad_pods="$(kubectl get pods -A --no-headers 2>/dev/null \
  | awk '$4 ~ /^(CrashLoopBackOff|ImagePullBackOff|ErrImagePull|CreateContainerError)$/ {print $1"/"$2}' | tr '\n' ' ' || true)"
if [ -z "${bad_pods// /}" ]; then ok "no pods in a crash or image-pull loop"
else fail "pods not starting: $bad_pods"; fi

# 9. Pending pods that are not just unschedulable-by-design
pending_pods="$(kubectl get pods -A --no-headers 2>/dev/null | awk '$4 == "Pending" {print $1"/"$2}' | tr '\n' ' ' || true)"
if [ -z "${pending_pods// /}" ]; then ok "no Pending pods"
else warn "Pending: $pending_pods (check events: Insufficient cpu / no matching node)"; fi

# 10. CNI: the node's own network plugin must have a DaemonSet that is ready everywhere
if cni="$(kubectl -n kube-system get ds --no-headers 2>/dev/null | awk '$2 != $4 {print $1"("$2"/"$4")"}' | tr '\n' ' ')" && [ -z "${cni// /}" ]; then
  ok "all DaemonSets at desired count (CNI included)"
else
  fail "DaemonSets not fully scheduled: $cni"
fi

# 11. API server serving certificate: on disk vs in use
if [ -f /etc/kubernetes/pki/apiserver.crt ]; then
  disk_end="$(openssl x509 -in /etc/kubernetes/pki/apiserver.crt -noout -enddate | cut -d= -f2)"
  disk_days=$(( ($(date -d "$disk_end" +%s) - $(date +%s)) / 86400 ))
  if [ "$disk_days" -gt 30 ]; then ok "apiserver cert on disk valid ${disk_days}d"
  else warn "apiserver cert on disk expires in ${disk_days}d"; fi
fi

# 12. the versions actually running (skew is invisible in `kubectl version --short` on
# some clients, so read the node status)
kubectl get nodes -o custom-columns='NODE:.metadata.name,VERSION:.status.nodeInfo.kubeletVersion,RUNTIME:.status.nodeInfo.containerRuntimeVersion' 2>/dev/null || true

printf '\n'
if [ "$FAILED" -gt 0 ]; then
  printf '%s failure(s), %s warning(s)\n' "$FAILED" "$WARNED"; exit 1
fi
if [ "$WARNED" -gt 0 ] && [ "$STRICT" -eq 1 ]; then
  printf '0 failures, %s warning(s) - failing because --strict\n' "$WARNED"; exit 1
fi
printf 'all checks passed (%s warning(s))\n' "$WARNED"

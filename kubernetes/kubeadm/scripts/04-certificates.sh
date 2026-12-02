#!/usr/bin/env bash
# Certificate operations: survey, renew, regenerate kubeconfigs.
#
#   sudo ./04-certificates.sh check            # check-expiry, with the CA
#   sudo ./04-certificates.sh renew            # renew all + restart consumers
#   sudo ./04-certificates.sh renew apiserver  # one certificate
#   sudo ./04-certificates.sh kubeconfigs      # regenerate the *.conf files
#
# The step everyone forgets: renewing writes files, running processes keep the old certs.
# `renew` restarts the kubelet and recycles the static pods here; on a multi-control-plane
# cluster that must be done ONE NODE AT A TIME (see docs/06-certificates.md).
set -euo pipefail

ACTION="${1:-check}"
shift || true
KUBECONFIG_OUT="${KUBECONFIG_OUT:-/etc/kubernetes/admin.conf}"
CONFIG="${CONFIG:-$(dirname "$0")/../config/init-config.yaml}"

if [ "$(id -u)" -ne 0 ]; then printf 'must run as root\n' >&2; exit 2; fi

recycle_static_pods() {
  # Move the manifests away and back: the kubelet watches that directory, so this is the
  # supported way to restart a static pod without rebooting the host.
  local d=/etc/kubernetes/manifests
  printf '  recycling static pods (api server restarts: brief API outage on this node)\n'
  mkdir -p /tmp/manifests.bak
  for f in "$d"/*.yaml; do
    [ -e "$f" ] || continue
    mv "$f" /tmp/manifests.bak/
  done
  sleep 8
  mv /tmp/manifests.bak/*.yaml "$d"/
  printf '  waiting for the API server...\n'
  for _ in $(seq 1 30); do
    if kubectl --kubeconfig "$KUBECONFIG_OUT" get --raw /readyz >/dev/null 2>&1; then
      printf '  ok API server ready\n'; return 0
    fi
    sleep 3
  done
  printf 'API server did not come back within 90s: crictl ps, crictl logs\n' >&2
  return 1
}

case "$ACTION" in
  check)
    printf '== certificate survey\n'
    kubeadm certs check-expiry
    printf '\n== CA (this one is 10 years; it is also the backup you cannot lose)\n'
    openssl x509 -in /etc/kubernetes/pki/ca.crt -noout -subject -dates
    printf '\n== in service, not on disk (the two can differ after a renewal)\n'
    timeout 10 openssl s_client -connect "$(kubectl --kubeconfig "$KUBECONFIG_OUT" config view --minify -o jsonpath='{.clusters[0].cluster.server}' | sed -e 's|https://||' -e 's|/.*||')" \
      -servername kube-apiserver </dev/null 2>/dev/null | openssl x509 -noout -dates || \
      printf '  (could not reach the API server to compare)\n'
    printf '\n== pending CSRs (a backlog here means kubelet certs are not rotating)\n'
    kubectl --kubeconfig "$KUBECONFIG_OUT" get csr 2>/dev/null | head -10 || true
    ;;

  renew)
    TARGET="${1:-all}"
    printf '== renewing: %s\n' "$TARGET"
    # --config carries the certSANs; without it a renewal drops the VIP from the SAN list
    # and every client fails with "certificate is valid for cp1, ... not 10.10.10.10".
    if [ -f "$CONFIG" ]; then
      kubeadm certs renew "$TARGET" --config "$CONFIG"
    else
      kubeadm certs renew "$TARGET"
    fi

    systemctl restart kubelet
    printf '  ok kubelet restarted (picks up kubelet.conf + serving cert)\n'
    recycle_static_pods
    printf '\n  reminder: cp2/cp3 have their own certificates - run this on each.\n'
    ;;

  kubeconfigs)
    printf '== regenerating kubeconfigs\n'
    kubeadm init phase kubeconfig all --config "$CONFIG"
    printf '  ok admin.conf, controller-manager.conf, scheduler.conf, kubelet.conf\n'
    printf '\nA kubeconfig you copied elsewhere earlier still holds the OLD certificate.\n'
    printf 'Re-copy it, or it expires while the cluster is healthy.\n'
    ;;

  *)
    printf 'usage: %s {check|renew [name]|kubeconfigs}\n' "$0" >&2
    exit 2
    ;;
esac

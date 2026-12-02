# 06 — certificates: what expires, when, and how to renew without an outage

A kubeadm cluster has roughly 25 certificates and two CAs. The CA lives 10 years; almost
everything it signs lives **one year**. That asymmetry is the whole story: nothing breaks
for a year, then everything breaks at once, and the person who built the cluster has
moved on.

## The inventory

| Certificate | Signed by | Lifetime | Renewed by | What breaks when it expires |
|---|---|---|---|---|
| `ca.crt` | self | 10y | nothing (regenerate = new cluster) | every client, if lost — not if expired |
| `apiserver.crt` | ca | 1y | `kubeadm certs renew apiserver` | `kubectl` and every kubelet: TLS handshake failure |
| `apiserver-kubelet-client.crt` | ca | 1y | `kubeadm certs renew apiserver-kubelet-client` | `kubectl logs/exec` on every pod |
| `front-proxy-ca.crt` | self | 10y | — | aggregated APIs (metrics-server) |
| `front-proxy-client.crt` | front-proxy-ca | 1y | `kubeadm certs renew front-proxy-client` | `kubectl top` stops, extensions API degrades |
| `etcd/server.crt`, `peer.crt`, `healthcheck-client.crt`, `apiserver-etcd-client.crt` | etcd/ca | 1y | `kubeadm certs renew etcd-*` | etcd peers cannot talk: **no leader, cluster down** |
| `admin.conf`, `controller-manager.conf`, `scheduler.conf`, `kubelet.conf` | ca | embedded cert, 1y | `kubeadm certs renew <name>` / kubelet rotates its own | `kubectl` (admin), controllers stop reconciling |
| ServiceAccount signing key | — | no expiry | manual rotation | old tokens remain valid forever (that is the risk) |

`kubeadm certs check-expiry` is the only command needed for a survey:

```bash
sudo kubeadm certs check-expiry
# CERTIFICATE                EXPIRES                  RESIDUAL TIME   ...
# admin.conf                 Dec 02, 2027 11:04 UTC   364d            !!!
# apiserver                  Dec 02, 2027 11:04 UTC   364d            !!!
```

Note what "1 year" means here: kubeadm's own upgrade path renews all of them
automatically, so a cluster that is upgraded yearly never expires. **A cluster that is not
upgraded is the one that dies**, and it dies on the anniversary.

## Renewal, correctly

```bash
# 1. what is about to expire (and what the CA is)
sudo kubeadm certs check-expiry

# 2. renew (all, or one at a time)
sudo kubeadm certs renew all

# 3. restart the consumers - renewal writes files, running processes keep the old cert
sudo systemctl restart kubelet                 # kubelet.conf + its serving cert
sudo crictl pods --name kube-apiserver         # the static pod picks up the new files
                                               # on restart; touch the manifest or restart
                                               # the container:

# for a static pod, the file changed but the process did not. Either:
sudo mv /etc/kubernetes/manifests/kube-apiserver.yaml /tmp/ && sleep 5 && sudo mv /tmp/kube-apiserver.yaml /etc/kubernetes/manifests/
# ...which is a real API outage on a single-control-plane cluster. On 3 control planes do
# them one at a time and wait for `kubectl get --raw /readyz` to return ok in between.

# 4. kubeconfigs embed the old certs; regenerate them
sudo kubeadm init phase kubeconfig all --config /root/init-config.yaml
sudo cp /etc/kubernetes/admin.conf ~/.kube/config

# 5. verify with a real handshake, not by looking at dates
echo | openssl s_client -connect 10.10.10.10:6443 -showcerts 2>/dev/null | openssl x509 -noout -dates
kubectl get --raw /healthz
```

The step people skip is 3. Renewing writes `/etc/kubernetes/pki/apiserver.crt`; the
running apiserver holds the old one in memory until it restarts. The cluster then has a
valid certificate on disk, an expiring one in use, and a renewal that "did not work".

## kubelet certificates rotate by themselves

The kubelet's **client** certificate is renewed automatically (it holds a token/cert and
requests a new one at ~70% of its life). The **serving** certificate is not, unless:

```yaml
nodeRegistration:
  kubeletExtraArgs:
    - name: rotate-server-certificates
      value: "true"
```

`init-config.yaml` sets it. The consequence is CSRs appear in the cluster, and something
must approve them — either a human (`kubectl certificate approve`), or
`kube-controller-manager --cluster-signing-duration` + the `csrapproving` controller with
`RotateKubeletServerCertificate`. Without the extra arg, `kubelet` serving certs are
self-signed and `kubectl logs` works because apiserver skips verification for kubelets
(`--kubelet-certificate-authority` unset) — a quiet security gap rather than a failure.

```bash
kubectl get csr                                        # Pending ones are a backlog, not noise
kubectl certificate approve <name>
```

## External CA mode (when a company PKI owns TLS)

`kubeadm init` can use a CA it did not create:

```bash
# put ca.crt and ca.key in /etc/kubernetes/pki BEFORE init, then:
kubeadm init --config init-config.yaml    # with the pki dir already populated
```

Two consequences worth stating before you choose it:

1. `--upload-certs` cannot help: the CA **key** is what gets uploaded, and in external-CA
   mode kubeadm does not hold it. Every new control plane needs the signed certs copied
   manually (`kubeadm init phase certs --config` with the files in place).
2. Certificate renewal becomes a PKI ticket, not a command — which is either governance
   working or an outage waiting for an approvals queue.

## Backing up the PKI

`/etc/kubernetes/pki` is not in etcd and not in Velero's default scope for a rebuilt
cluster. Back it up with the etcd snapshot, encrypted, off-cluster:

```bash
sudo tar czf /root/pki-$(date +%F).tgz -C /etc/kubernetes pki
# then move it to silo like the etcd snapshot; the two are one backup unit
```

Losing `ca.key` is not fatal while the cluster runs — it is fatal the moment you need to
add a control plane, renew a certificate kubeadm cannot sign, or issue a new
ServiceAccount key. Losing `sa.key` invalidates every ServiceAccount token in the cluster
at once, and every pod restarts into `Unauthorized`.

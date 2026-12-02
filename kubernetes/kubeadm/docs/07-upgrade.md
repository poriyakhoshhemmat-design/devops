# 07 — upgrading, and why there is no rollback

kubeadm can upgrade a cluster. It cannot downgrade one. etcd's schema is migrated forward
by the new apiserver and controller-manager; the old binaries do not understand what they
wrote. So the upgrade procedure is written to be **interruptible and resumable**, not
reversible.

## Version rules (they are not advice)

| Component | Allowed skew vs apiserver | Notes |
|---|---|---|
| kubelet | up to 2 minors behind | the only reason a rolling upgrade works at all |
| kube-proxy | same minor as kubelet | shipped with kubeadm, upgraded with it |
| kubectl | ±1 minor | a 1.30 kubectl talking to a 1.31 API server is fine; the reverse is not guaranteed |
| kubeadm | same minor as the target | `kubeadm upgrade` refuses to jump more than one minor |
| control plane components | must match each other | kubeadm sequences this |

**You upgrade one minor at a time.** 1.29 → 1.31 is two upgrades, not one. And the target
minor must be released and supported — there is no "skip to the latest".

## The order (3 control planes, N workers)

```
1. read the release notes for every minor you are crossing (deprecations!)
2. etcd snapshot, verified            ← the only rollback that exists
3. cp1: upgrade kubeadm (package) → kubeadm upgrade plan → apply → cordon/drain → kubelet
4. wait: kubectl get --raw /readyz == ok, then 5 minutes of clean logs
5. cp2, cp3: same, one at a time
6. workers: one at a time, drain → kubelet+kubectl → uncordon
7. upgrade the addons whose CRDs the new version changed (ingress, cert-manager, operator CRDs)
8. re-run the validation in kubernetes/Makefile against the new version
```

Step 2 before anything else. The snapshot is the only way back, and it is minutes of
downtime — so it is taken with the cluster still healthy, deliberately.

## The commands, per node

```bash
# --- control plane node ---
sudo apt-mark unhold kubeadm
sudo apt-get install -y kubeadm=1.31.4-1.1          # the TARGET minor, patch pinned
sudo apt-mark hold kubeadm
kubeadm version -o short

sudo kubeadm upgrade plan                            # what is possible, and what breaks
sudo kubeadm upgrade apply v1.31.4 --yes              # cp1 only: applies to the cluster
#   cp2/cp3 use:  sudo kubeadm upgrade node

sudo kubectl drain cp1 --ignore-daemonsets --delete-emptydir-data
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet=1.31.4-1.1 kubectl=1.31.4-1.1
sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload && sudo systemctl restart kubelet
sudo kubectl uncordon cp1

# --- worker ---
sudo kubectl drain worker1 --ignore-daemonsets --delete-emptydir-data
sudo apt-mark unhold kubeadm kubelet kubectl && sudo apt-get install -y kubeadm=1.31.4-1.1 kubelet=1.31.4-1.1 kubectl=1.31.4-1.1
sudo kubeadm upgrade node                             # writes the new kubelet config
sudo systemctl daemon-reload && sudo systemctl restart kubelet
sudo kubectl uncordon worker1
```

Note the two different sub-commands: `upgrade apply` (cp1, once, updates cluster-wide
state) and `upgrade node` (every other node, idempotent, node-local). Running `apply` on
cp2 fails with "a cluster with the same name already exists" style errors and is harmless
— running `node` on cp1 is what leaves the cluster's config stale.

## `upgrade plan` output, read properly

```
Components that must be upgraded manually after you have upgraded the control plane with 'kubeadm upgrade apply':
COMPONENT   CURRENT   TARGET
kubelet     v1.30.6   v1.31.4      ← per node, the kubelet is your job
CoreDNS     v1.11.1   v1.11.3      ← `kubeadm upgrade apply` does this one
kube-proxy  v1.30.6   v1.31.4      ← done by kubeadm
```

`kubeadm upgrade plan` also prints "UPGRADE PATH" and, importantly, **"ADDITIONAL
API VERSIONS"** when an API this cluster uses is being removed in the target minor. That
section is the one to read twice: `autoscaling/v2beta2` → gone in 1.26, `policy/v1beta1`
→ gone, `PodSecurityPolicy` → gone. An upgrade that succeeds and then leaves an HPA
unmanageable because its API version was removed is the normal shape of this failure.

## The five ways this goes wrong

1. **etcd and kubelet upgraded on the same host at the same moment.** Control plane
   components are upgraded by `kubeadm upgrade apply`; the kubelet on that node must come
   after, and the node must be cordoned. Doing both at once on a single-control-plane
   cluster is a hard outage with no snapshot taken at the right moment.
2. **The addons' CRDs were not updated.** A new API server validating an object written by
   an old CRD schema rejects it. Upgrading Prometheus Operator or ingress-nginx is part of
   the cluster upgrade, not a separate chore.
3. **`apt-mark hold` was forgotten earlier**, so `apt-get upgrade` moved kubelet ahead of
   the control plane and the kubelet is now 2 minors newer — outside the skew policy, and
   it fails to register.
4. **A PDB blocks the drain.** The upgrade stalls mid-node with a partially upgraded
   cluster. Check `kubectl get pdb -A` before starting; a PDB with `minAvailable ==
   replicas` cannot be satisfied during a drain of anything it protects.
5. **Nothing verified afterwards.** The upgrade "succeeded", and CNI/CSI/DNS are quietly
   broken. `../scripts/verify-cluster.sh` exists for this: run it after every node.

## Rollback, honestly

| Want | Reality |
|---|---|
| "downgrade kubeadm" | not supported. The etcd schema is already migrated |
| "restore the etcd snapshot" | works, and gives you the cluster as of the snapshot — including the workload state you have since changed. Downtime = restore time |
| "restore the VM" | works if the VM's disk had the old everything, and every other node is also restored. In practice: a rebuild |
| "blue/green the control plane" | possible with a second cluster and moving workloads; that is a migration, not an upgrade |

This is why the snapshot is taken first and the release notes are read first: after
`apply`, the only exit is backwards through a backup.

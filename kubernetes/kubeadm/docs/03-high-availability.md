# 03 — high availability: the VIP, the quorum, and what "3 nodes" buys you

## The failure model

A control plane node holds: the API server, controller-manager, scheduler, and an etcd
member. HA means the cluster keeps accepting writes when **one** of them is gone:

| Nodes | etcd quorum | Survives | Notes |
|---|---|---|---|
| 1 | 1 | nothing | a kubelet restart is a full outage |
| 2 | 2 | nothing | worse than 1: no failure tolerance, twice the cost — never do this |
| 3 | 2 | 1 node | the minimum sensible control plane |
| 5 | 3 | 2 nodes | for larger clusters; write latency grows with each member |
| 7+ | 4 | 3 | etcd's own guidance: beyond 5 the write path suffers more than the resilience gains |

Even numbers are the classic mistake: 2 members cannot lose one (quorum is 2), 4 members
cannot lose two cleanly (they split 2-2). The count must be odd.

## The VIP

`controlPlaneEndpoint: 10.10.10.10:6443` is a string. Something has to own the address:

| Option | How | Trade |
|---|---|---|
| **kube-vip** (used here) | static pod on each control plane, ARP for the VIP | no external dependency, fails over in ~2s, ARP-only so it must be in the same L2 segment |
| HAProxy + keepalived | separate pair of VMs, or on the control planes | works across L3, one more thing to patch; the LB pair becomes a tier you must also make HA |
| hardware / cloud LB | provider | nothing to run, but the cluster now depends on infrastructure you may not control |

kube-vip manifest essentials (it is a static pod, so it survives the API server being
down — which is the entire point):

```yaml
# /etc/kubernetes/manifests/vip.yaml  — apply on cp1, cp2, cp3 BEFORE kubeadm init
apiVersion: v1
kind: Pod
metadata:
  name: kube-vip
  namespace: kube-system
spec:
  hostNetwork: true
  containers:
    - name: kube-vip
      image: nexus.lab.internal:5003/kube-vip/kube-vip:v0.8.7
      args: ["manager"]
      env:
        - { name: vip_arp,          value: "true" }
        - { name: port,             value: "6443" }
        - { name: vip_interface,    value: "eth0" }
        - { name: vip_cidr,         value: "32" }
        - { name: cp_enable,        value: "true" }
        - { name: vip_address,      value: "10.10.10.10" }
        # Leader election through the API server: without it, two nodes can ARP for the
        # VIP at once and the address flaps, which looks like random TLS timeouts.
        - { name: cp_namespace,     value: "kube-system" }
        - { name: svc_enable,       value: "false" }
```

`svc_enable: false` = the VIP is only for the control plane, not for `type: LoadBalancer`
Services. Turning both on in one instance is how a Service and the API server end up
fighting over an address.

## Adding a control plane node

```bash
# on cp1: a fresh certificate key (the one from `init --upload-certs` expires in 2h)
sudo kubeadm init phase upload-certs --upload-certs
#   [upload-certs] Using certificate key: 3f1a...c9
#   also: kubeadm token create  (a token older than 24h is expired)

# on cp2, with its own advertiseAddress in join-controlplane.yaml
sudo kubeadm join 10.10.10.10:6443 \
  --config /root/join-controlplane.yaml \
  --certificate-key 3f1a...c9 \
  --v=2

# verify: three members, one leader
sudo crictl exec $(sudo crictl ps -q --name etcd) etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key member list -w table
```

The new node holds an etcd member the moment it starts — that is why joining is not free:
during the join the cluster runs with 3 members where one is catching up, and a second
failure in that window loses quorum.

## Removing a control plane node (this is the dangerous one)

```bash
# 1. from a healthy member: remove the etcd member FIRST
sudo crictl exec $(sudo crictl ps -q --name etcd) etcdctl \
  --endpoints=https://127.0.0.1:2379 --cacert=... --cert=... --key=... \
  member remove <member-id>

# 2. then delete the node object
kubectl delete node cp3

# 3. on the removed host
sudo kubeadm reset -f && sudo rm -rf /var/lib/etcd /etc/kubernetes
```

Deleting only the node object leaves an etcd member voting that no longer exists. That
member still counts for quorum: with 3 members and one vanished, the cluster tolerates no
further failure — and if a second node goes, etcd is permanently unavailable even though
two of three hosts are fine. **This is the most common way a small cluster is lost.**

## Stacked vs external etcd

| | Stacked (this directory) | External |
|---|---|---|
| members | one per control plane | dedicated hosts, own certs and lifecycle |
| failure coupling | one node loss = apiserver **and** one vote | apiserver loss does not touch etcd |
| cost | 0 extra hosts | +3 hosts minimum |
| rebuild | a control plane rebuild includes an etcd restore | independent |
| choose when | ≤ 5 control planes, one physical site | strict durability requirements, or etcd I/O contention with the API server |

Moving from stacked to external later is possible (`etcdctl member add` + rewrite the
ClusterConfiguration) but it is a maintenance-window project, not a config change. Decide
before the cluster exists.

## What HA does not fix

- **the VIP's L2 segment.** If the control planes sit in different subnets, ARP-based VIPs
  cannot move; you need BGP (`vip_bgp`) or a real load balancer.
- **a lost CA.** Three nodes with the same CA is one CA. Back up
  `/etc/kubernetes/pki/ca.key` off-cluster, encrypted, and know who can decrypt it.
- **split brain on the workload side.** Two API servers with different etcd states is not
  possible (quorum forbids it), but a partitions CNI can still let two nodes think they
  own the same IP — that is CNI design, not control plane HA.

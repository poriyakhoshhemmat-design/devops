# 0005 — stacked etcd, three control planes

**Status:** accepted · **Date:** 2026-12

## Context

A self-hosted cluster with three hosts available for the control plane. etcd is the only
copy of the cluster's state; its failure model decides everything else.

## Decision

Three control planes, each running API server + controller-manager + scheduler + **etcd, as
members of a stacked cluster**, with a kube-vip ARP address as `controlPlaneEndpoint`.

## Alternatives rejected

| Option | Why not |
|---|---|
| **2 control planes** | quorum is 2, so *no* failure is tolerated — the same availability as one node, at twice the cost. This is the single most common small-cluster mistake and the reason `verify-cluster.sh` fails on it explicitly |
| **1 control plane + backups** | a kubelet restart is a full outage, and `kubeadm upgrade` has no second node to fail over to |
| **external etcd (3 dedicated hosts)** | +3 machines for a cluster whose API server load does not contend with etcd I/O. Correct at 5+ control planes or when etcd latency is measurable — not here |
| **kube-vip BGP instead of ARP** | only needed when the control planes are not in one L2 segment. ARP failover is ~2s with no external dependency |
| **HAProxy + keepalived pair** | works across L3, but adds a tier that must itself be made HA, and that tier becomes the new single point of failure |

## Consequences

Good: any one control plane can be lost — node failure, upgrade, reboot — and the cluster
keeps accepting writes. `kube-vip` is a static pod, so it survives the API server being down.

Bad: **one node loss is simultaneously an API server and an etcd vote.** With three members
the cluster then tolerates nothing further until the node returns. This is why
`kubernetes/kubeadm/scripts/02-join-control-plane.sh` warns that a join adds a vote, and why
`verify-cluster.sh` fails on an unstarted member.

Bad: a control-plane rebuild is also an etcd restore, so the recovery procedure in
`kubernetes/kubeadm/docs/04-etcd.md` is longer than "restart the node".

Bad: removing a node requires removing the etcd member **first**; deleting only the Node
object leaves a phantom vote that keeps counting toward quorum. The docs say this in the
destructive-procedure section, and the restore script refuses to run while more than one
member is reachable.

## Revisit if

Control planes exceed five; etcd `disk_wal_fsync` p95 exceeds 25 ms on hardware that the API
server is also competing with; or a second site is needed (stacked etcd across a WAN is a
latency experiment you will lose).

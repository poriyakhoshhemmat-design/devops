# 0006 — keep both install paths: kubeadm and kubespray

**Status:** accepted · **Date:** 2026-12

## Context

Two ways to build the same cluster. One is a maintained Ansible collection that encodes
membership, certificates, upgrades and the offline image contract. The other is ~14 kubeadm
commands that a human has to understand.

Keeping both is real duplication: two inventories, two image contracts, two upgrade stories.

## Decision

Keep both, and document them **differently**. `kubernetes/kubeadm/` explains the mechanism
(what each phase writes, what breaks, how to diagnose it); `kubernetes/kubespray/` is the
operational path (pinned version, inventory, offline contract, playbooks). Neither is
presented as the demo version of the other.

## Alternatives rejected

| Option | Why not |
|---|---|
| **kubespray only** | every kubespray failure is one of kubeadm's mechanisms. A team that only knows `ansible-playbook cluster.yml` cannot tell a bad bootstrap token from a bad CA hash from an etcd without quorum — and will re-run the playbook, which is the worst response |
| **kubeadm only** | you own the upgrade sequence, the cert rotation, the etcd membership and the image mirroring forever. That is a decision, not a shortcut, and it should not be the default |
| **kubeadm as a "learning" appendix** | it would be read as a toy. It is not: the config has audit logging, an 8 GiB etcd quota, VIP certSANs and a reserving kubelet, and CI validates it with the real binary |
| **one path with a `--mode` flag** | the two have different failure domains and different artefacts (an inventory vs a config file). Merging them would hide both |

## Consequences

Good: the kubeadm documents are where the troubleshooting tables live, and they are useful to
a kubespray operator too — a node that will not join fails the same way whoever built the
cluster.

Good: the escape hatch exists. If kubespray's assumptions (supported distro, a particular
CNI, clean hosts) do not hold, there is a path that does not require forking it.

Bad: **the offline contract is maintained twice** — `kubernetes/kubespray/inventory/prod/group_vars/all/offline.yml`
and `kubernetes/kubeadm/config/containerd.toml`. The kubespray side names five Nexus repos and
the kubeadm side names five mirrors, and they must agree with nginx; `00-preflight.sh` checks
the kubeadm side at install time (`SystemdCgroup` and a Nexus sandbox image). Two places, one
contract — acceptable, but not free.

Bad: readers may pick the wrong one. `kubernetes/README.md` opens with which to run and why
the other exists, and `docs/reading-paths.md` repeats it for the reviewer case.

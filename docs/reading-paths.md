# Reading paths

524 files, 13 sections. Nobody reads it top to bottom, and nobody should. Pick the path that
matches why you are here — each is 3–6 files and about 20 minutes.

---

## The short version (~15 min)

The four pages that answer "what is this, and is it real": `verification.md` (executed vs
reviewed, per section), `field-notes.md` (what broke and what changed), the ADRs (the
rejected options), and the changelog (what replaced what).

| # | File | What to look for |
|---|---|---|
| 1 | [`docs/verification.md`](verification.md) | the ledger: what was executed, what is only config review, what is blocked and why. Start here — it is the page that makes the rest trustworthy |
| 2 | [`docs/field-notes.md`](field-notes.md) | 11 real failures from building this, each with the gate that now catches it |
| 3 | [`docs/decisions/`](decisions/) | 8 decision records — especially 0002 (values-only Helm) and 0005 (stacked etcd): the rejected options are the content |
| 4 | [`.gitlab-ci.yml`](../.gitlab-ci.yml) and [`.github/workflows/validate.yml`](../.github/workflows/validate.yml) | the gates actually run, with comments on why two are `allow-failure` |
| 5 | [`kubernetes/README.md`](../kubernetes/README.md) → [`../kubernetes/kubeadm/docs/09-troubleshooting.md`](../kubernetes/kubeadm/docs/09-troubleshooting.md) | depth check: runbooks and failure modes, not feature lists |

---

## "I am on call tonight and something is broken" (~5 min)

Go to the runbook, not the design doc.

| Symptom | Go to |
|---|---|
| cluster/API problem | [`kubernetes/docs/runbooks/first-responder.md`](../kubernetes/docs/runbooks/first-responder.md) |
| a node will not drain | [`kubernetes/docs/runbooks/node-drain.md`](../kubernetes/docs/runbooks/node-drain.md) |
| etcd is down or out of space | [`kubernetes/kubeadm/docs/04-etcd.md`](../kubernetes/kubeadm/docs/04-etcd.md) → [`../kubernetes/kubeadm/scripts/06-etcd-restore.sh`](../kubernetes/kubeadm/scripts/06-etcd-restore.sh) |
| database failover / node recovery | [`relational/runbooks/`](../relational/runbooks/) |
| storage pool full / OSD down | [`proxmox/storage/runbooks/`](../proxmox/storage/runbooks/) |
| object storage node or site loss | [`object-storage/silo/runbooks/`](../object-storage/silo/runbooks/) |
| alerting/queue backlog | [`observability/zabbix/runbooks/`](../observability/zabbix/runbooks/) or [`observability/prometheus-stack`](../observability/prometheus-stack) |
| "is it broken or is it me?" | `kubernetes/kubeadm/scripts/verify-cluster.sh` — 12 checks, exit code says it |

---

## "I want to build this cluster myself" (~2 h)

1. [`kubernetes/kubeadm/README.md`](../kubernetes/kubeadm/README.md) — what init/join actually
   do, phase by phase, and what lands in `/etc/kubernetes`
2. [`../kubernetes/kubeadm/docs/01-preflight.md`](../kubernetes/kubeadm/docs/01-preflight.md) — the host
   requirements and why each exists
3. [`../kubernetes/kubeadm/docs/03-high-availability.md`](../kubernetes/kubeadm/docs/03-high-availability.md)
   — the VIP, quorum, why never two control planes
4. [`kubernetes/kubespray/README.md`](../kubernetes/kubespray/README.md) — the maintained path
   and the offline contract (if you have Nexus) or `../kubernetes/kubeadm/docs/08-offline-nexus.md`
5. [`kubernetes/manifests/README.md`](../kubernetes/manifests/README.md) — what to put on it,
   and the order that actually matters

---

## "I need the offline/air-gapped story" (~40 min)

| # | File | Why |
|---|---|---|
| 1 | [`decisions/0003-nexus-one-proxy-per-upstream.md`](decisions/0003-nexus-one-proxy-per-upstream.md) | why five proxies and not one |
| 2 | [`nexus/docs/02-repository-layout.md`](../nexus/docs/02-repository-layout.md) | the inventory: proxy vs hosted vs group |
| 3 | [`kubernetes/../kubernetes/kubeadm/docs/08-offline-nexus.md`](../kubernetes/kubeadm/docs/08-offline-nexus.md) | the five separate places an image URL comes from |
| 4 | [`kubernetes/kubespray/inventory/prod/group_vars/all/offline.yml`](../kubernetes/kubespray/inventory/prod/group_vars/all/offline.yml) | every URL and image redirected, and `check-offline-contract.py` proving the three tables agree |

---

## "I want to see the databases work" (~30 min)

1. [`relational/README.md`](../relational/README.md) — the topology decision (single node vs cluster), and why the schema is the feature
2. [`relational/single-node/postgresql/README.md`](../relational/single-node/postgresql/README.md)
   — the one with a real `select version()` from a live container
3. [`relational/single-node/mssql/README.md`](../relational/single-node/mssql/README.md) — the
   `CHECK_POLICY` password gotcha that cost a debugging cycle (`field-notes.md` #7)
4. [`relational/cluster/README.md`](../relational/cluster/README.md) — when a cluster is
   justified, and Patroni/Galera with their runbooks
5. [`nosql/README.md`](../nosql/README.md) — the other trade: Redis as a cache vs a queue, and
   why MongoDB should be a replica set even with one node

---

## "I only want the security work" (~20 min)

1. [`devsecops/README.md`](../devsecops/README.md) — SAST/DAST/secret-scan/policy/supply-chain
2. [`devsecops/sast/trivy/README.md`](../devsecops/sast/trivy/README.md) + `docs/field-notes.md` #1
   — the CRITICAL that a `resources: ["*"]` role produced, and the fix
3. [`devsecops/dast/docs/authorized-testing.md`](../devsecops/dast/docs/authorized-testing.md) —
   the authorisation gate in front of active scanning, with distinct exit codes
4. [`decisions/0008-dated-path-scoped-suppressions.md`](decisions/0008-dated-path-scoped-suppressions.md) — why the
   suppression file has dates

---

## "I just want to run the checks" (~2 min)

```bash
python3 scripts/check-refs.py                  # 417 doc references
shellcheck -S warning $(git ls-files '*.sh')   # 54 scripts
helm/scripts/check-charts.py                   # 13 releases: pins, ordering, registry
kubeadm config validate --config kubernetes/kubeadm/config/init-config.yaml
kubeconform -strict -kubernetes-version 1.31.0 kubernetes/manifests/*/*.yaml
```

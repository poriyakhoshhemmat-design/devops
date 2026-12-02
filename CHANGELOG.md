# Changelog

Not a release log — nothing here is versioned for consumption. It is the **shape of the
work**, so a reader can see how this repository was built and in what order the ideas
arrived. One entry per meaningful change; dates are when the change was made.

The convention: every entry says what changed and, when it matters, **what it replaced**.

---

## 2026-12-02

### Added — the gates that make the claims true

- **`.gitlab-ci.yml`** — 8 jobs running the checks the section READMEs cite: doc
  references, shellcheck, YAML parse, the 8 python checkers, `kubeadm config validate`
  against the pinned binary, `kubeconform -strict`, Helm renders, compose config, `tofu
  validate`. The two that need a shared runner capability (Helm chart repos, docker-in-docker)
  are `allow_failure` with the reason in the file.
- **`scripts/check-refs.py`** — resolves 417 backticked paths and markdown links across 145
  files. On first run it found **113 broken references in 64 files**: leftovers from three
  directory renames and a habit of writing `scripts/<file>.sh` from inside a `docs/` directory.
- **`docs/verification.md`** — the executed / reviewed / blocked ledger, with the exact
  blocker named for each blocked item.
- **`docs/field-notes.md`** — 11 real failures from building the repo, each with symptom,
  cause, fix, and the gate that now catches it.
- **`docs/decisions/`** — 8 ADRs, each listing the alternatives that were rejected and why.
- **`docs/reading-paths.md`** — six paths by intent (reviewer, on-call, builder, air-gapped,
  databases, security) instead of one giant table of contents.

### Changed — naming, because the old names lied

- **`production/` → `manifests/` (under `kubernetes/`)**, numeric prefixes dropped. The name
  described an environment, and `01…09` asserted an apply order that only exists for the
  first six entries. Ordering now lives in a table where it can be argued (ADR 0007).
- **`bootstrap/` → `kubeadm/` (under `kubernetes/`)**, expanded from 3 scripts to a full
  section: 4 config files (all validated by the real v1.31.4 binary), 10 documents, 9
  lifecycle scripts. `production/`-style naming had hidden the fact that there was nothing
  explaining how `kubeadm init` works.
- `kubernetes/Makefile`: `validate-production` → `validate-manifests`, plus
  `validate-kubeadm`. `K8S_VERSION` 1.30 → 1.31 to match what the manifests are validated
  against.

### Fixed — real defects found by the new gates

- cert-manager values used `crd.enabled`; the chart schema requires `crds`. `helm lint` does
  not catch this, `helm template` does.
- cass-operator was pinned to `1.22.0` (the operator's appVersion). The chart is `0.68.1`.
- three kubeadm configs were invalid: `discovery.timeout` (moved to `timeouts.discovery`),
  `nodeRegistration.labels` (does not exist), and a duplicate `kubeletExtraArgs` key.
- 113 documentation references pointed at files that no longer existed.

### Added — Helm section

13 releases as values-only: ingress-nginx, cert-manager, external-secrets, Vault (Raft ×3),
kube-prometheus-stack, Loki, CloudNativePG (+ Cluster/ScheduledBackup/Pooler), cass-operator
(+ a 3-rack datacenter), Altinity ClickHouse (+ 3 Keeper), Strimzi Kafka (KRaft), Redis,
Velero, Argo CD. Pinned and wave-ordered in one `helmfile.yaml`; 12 of 13 rendered against
their real upstream charts.

### Added — earlier in the same build

- `kubernetes/kubespray/` — pinned v2.26.0 / k8s v1.31.4, 3 CP + 3 workers, kube-vip,
  fully offline (every URL → Nexus raw, every image → one of five Nexus proxies).
- `kubernetes/manifests/` — 9 reference sets, 36 objects `kubeconform -strict` valid.
- `kubernetes/addons/`, `apps/` overlays, `platform/` quotas, 4 runbooks.
- `observability/` split three ways (Prometheus stack, Zabbix, ELK) with the comparison
  table that explains the split.
- `databases/` — four engines started live, two cluster designs, runbooks.
- `devsecops/sast` (snyk, trivy, sonarqube) and `devsecops/dast` (ZAP, scope-gated).
- `nexus/`, `object-storage/silo/`, `proxmox/`, `infrastructure-as-code/`, `ci-templates/`.

---

## How entries are written

One line for the change, one line for why when the why is not obvious, and the old name in
backticks when something was replaced — a changelog that only lists additions is a list of
features, not a record of decisions.

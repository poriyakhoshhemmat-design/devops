# Changelog

Not a release log — nothing here is versioned for consumption. It is the **shape of the
work**, so a reader can see how this repository was built and in what order the ideas
arrived. One entry per meaningful change; dates are when the change was made.

The convention: every entry says what changed and, when it matters, **what it replaced**.

---

## 2026-12 — the gates came out

**Removed:** `.github/workflows/validate.yml`, `.gitlab-ci.yml`, `.pre-commit-config.yaml`, the
fourteen checker scripts (`check-refs`, `check-charts`, `check-policies`, `check-org-policies`,
`check-groovy`, the three `check-configs`, `check-devsecops`, `check-dast-configs`,
`check-offline-contract`, `audit-terraform`, `check-kubeadm-configs`), every `make validate`
target in the 21 Makefiles, `docs/verification.md`, and the "Proof it holds" column in the
section table.

**Why.** This is a template, not a product. It gets copied, cut down and pointed at a real
environment, and the environment wins every argument — so a CI pipeline that proves the
template is *internally consistent* is work spent on the version that is about to be replaced.
The scaffolding had also grown into a second subject: a reader arriving for the Postgres
failover drill met a verification ledger first.

**What replaced it.** The configs, the explanations and the runbooks stay exactly as they
were; the honesty stays too, as prose. Where a section used to say "gate: passing", it now says
what has *not* been run here and why (`observability/elk-stack` still says the stack has never
started; `nosql` still says the failover drills are documented, not executed). The failure
notes in `docs/field-notes.md` keep the lesson and lose the "**Gate.**" line that pointed at a
script which no longer exists.

**What was lost, plainly.** Nothing now fails when a rename leaves a dead link, when a chart
pin drifts, or when a secret is about to be committed. If any of that matters again, the
`.pre-commit-config.yaml` with gitleaks is eight lines and
`devsecops/secrets/` still has the config to feed it.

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
- **`docs/reading-paths.md`** — six paths by intent (short version, on-call, builder, air-gapped,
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

## 2026-12-02 — AWS and GCP sections

### Added — `aws/` (22 files)

Eight documents and the artefacts they describe: SCPs (root user, region lock, detection
protection, IMDSv2, no long-lived credentials), IAM trust policies with a pinned `sub` for
GitHub OIDC, a permissions boundary, bucket policies that deny non-TLS, a **network module**
(3 tiers × 3 AZ, gateway endpoints free, interface endpoints opt-in, data tier with no default
route, flow logs), a **state bootstrap module** (S3 + object lock + DynamoDB lock + `prevent_destroy`),
and an environment composition that validates against the real provider.

Docs: account structure and SCP composition, network with the cost arithmetic, identity
evaluation order, EKS's five differences, data (Multi-AZ vs Aurora, PITR, Object Lock), detection
in a separate account, cost, reliability (RTO/RPO), troubleshooting.

Runbooks: region failover, account compromise (containment via a deny-everything SCP), state lock.

### Added — `gcp/` (18 files)

Six org policy constraints (no service-account keys, no public buckets, no default-SA Editor,
no external IPs, EU-only, OS Login) with a checker that fails a critical control shipping in
`dryRun`; a **global VPC module** (regional subnets, Cloud NAT with reserved IPs, Private
Google Access, hierarchical firewall); an environment composition with a budget resource; and
seven documents — org/project hierarchy, network (including the global-VPC egress trap),
Workload Identity Federation with the attribute condition, GKE Autopilot vs Standard, data
(Spanner is a rewrite, GCS minimum storage duration), security (VPC-SC vs org policy), cost and
troubleshooting.

Runbooks: leaked service-account key, regional failover.

### Fixed while building these

- **`tofu validate` rejected my own `dr_region` validation**: a variable validation may only
  reference its own variable. Replaced with a `check` block, which is the construct that spans
  two variables. Both clouds now assert `dr_region != region` that way.
- `scripts/check-refs.py` reported 19 false positives from `.terraform/` (vendored provider
  READMEs). It now skips every hidden directory, and `aws`/`gcp` were added to the section
  list so their docs resolve against their own root.
- The CI job called `check-groovy.py` with no argument; found by running the job's command
  locally.

### The policy gate was fixed, not documented around

`check-policies.py` applied one rule set to every document, so it reported four findings on
files where the rule does not apply: trust policies have no `Resource` (the role is the
resource) and a permissions boundary has no `Principal` (it applies to whoever it is attached
to). The first version of this entry described that as a known limitation. It was fixed
instead — the checker classifies the document (scp / trust / identity / resource) before
applying rules — and a deliberately injected `NotAction` deny still fails it, which is the
negative test that stops a gate from becoming decorative.

---

## 2026-12-02 — Redis and MongoDB, on VMs and on Kubernetes

### Added — `databases/single-node/{redis,mongodb}`

**Redis 7.4** as a *cache*, with the other two shapes documented in the same file: `queue`
(`noeviction` + AOF) and `sessions` (`volatile-lru`). The three settings that decide which
product you actually have are `maxmemory`, `maxmemory-policy` and `appendonly`, and the README
says what each failure looks like: a cache that OOM-kills instead of evicting, a queue that
silently drops jobs, a session store that logs everyone out on restart.

**MongoDB 7.0** as a **one-member replica set**, not a standalone — because a standalone cannot
run multi-document transactions, serve change streams, honour `retryWrites`, or produce a
consistent `mongodump --oplog`. Same config surface as the cluster version, and adding a second
node is one `rs.add()`.

### Added — `databases/cluster/{redis,mongodb}`

**Redis Sentinel**: 3 data nodes + 3 sentinels, quorum 2, `down-after 5s`, `failover-timeout
180s`, `min-replicas-to-write` as the split-brain guard. The README states the Sentinel-vs-Cluster
distinction that decides the key model (Cluster breaks multi-key operations across slots), and
includes the drill: stop the primary, watch the sentinels agree on a new one, restart it and
confirm it rejoins as a **replica** and does not reclaim the role.

**MongoDB 3-member replica set**: PSS, not PSA — an arbiter is a vote, not a copy, and after one
failure PSA leaves a single copy while `rs.status()` still says healthy. Covers `w:majority` +
`j:true`, `readPreference`, priorities 2/1/1, the oplog window as the number that predicts a
full resync, and `rs.stepDown()` as both the failover drill and the first step of an upgrade.

Both come with a checker that fails loudly (`check-redis-ha.sh`, `check-replica.sh`): exactly
one primary, replicas in sync, sentinels agreeing on the master, lag measured from oplog
timestamps rather than from a dashboard.

### Added — the Kubernetes form of the same decisions

`helm/charts/mongodb` (new) and `helm/charts/redis` (extended): `architecture: standalone |
replication | replicaset` is the deployment-shape decision, mirroring the compose split, and it
is now stated explicitly in both values files instead of implied. MongoDB adds hard anti-affinity
(three pods on one node is a replica set with one point of failure), a keyfile Secret you own
rather than a chart-generated one, `persistence.keep: true` so `helm uninstall` is not a
data-loss event, and a liveness probe that does *not* need credentials — a wrong Secret must not
look like a dead database.

`helmfile.yaml` now has 14 releases; mongodb sits in the same wave as redis.

### What was validated, and what was not

`docker compose config -q` on all four new stacks; `shellcheck -S warning` on the 7 new scripts
(which caught my own `# shellcheck disable` directives sitting on a compound `set -a; . file; set
+da` line, where they do not attach); `check-charts.py` on 14 charts; `check-refs.py` at 628
references. **Not executed**: the Redis and MongoDB images were not pulled here, so the failover
drills in the two cluster READMEs are documented, not run. `docs/verification.md` says that in
the same breath as the things that did run.

---

## 2026-12 — `databases/` became `relational/` and `nosql/`

**Renamed and split.** `databases/` argued two opposing things in one README ("the schema is a
feature" and "there is no schema, the application owns the invariants") and its engine table
mixed two different questions — which engine, and which data model. It is now two sections:
[`relational/`](relational) (Postgres, MySQL, MariaDB, SQL Server — schema is the feature) and
[`nosql/`](nosql) (Redis, MongoDB — schema is the application's problem). The topology split
from [ADR 0004](docs/decisions/0004-databases-split-by-topology.md) survives inside each; the split
itself is [ADR 0009](docs/decisions/0009-relational-vs-nosql.md).

Paths moved: every engine directory kept its name and moved one level under a new parent
(`relational/single-node/postgresql`, `nosql/cluster/redis`, …). **Nothing was re-created**:
compose project names were
pinned from the first commit (`db-postgres`, `pg-ha`, `mariadb-galera`, `db-redis-*`), so every
volume kept its identity through the move — the one thing that would have made this rename
expensive.

What the split bought: each section README now makes a single argument, the "does this data have
a shape I can write down?" question is asked where it belongs, and the nosql section can state
plainly that **neither Redis nor MongoDB is a system of record by default** without qualifying
it in the same breath as Postgres.

Gates after the move: `docker compose config -q` on all 10 stacks, `shellcheck` on 39 scripts,
`promtool` on the 21 rules, `check-charts` 14/14, `check-refs` 641 references across 189
markdown files, 0 broken.

## How entries are written

One line for the change, one line for why when the why is not obvious, and the old name in
backticks when something was replaced — a changelog that only lists additions is a list of
features, not a record of decisions.

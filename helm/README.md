# helm — values, not vendored charts

Every directory here is a **release definition**: a pinned chart version, a values file
tuned for production, and a README that says what each non-default value prevents. The
chart itself is never vendored — charts change weekly and a copied chart is a chart
nobody upgrades.

```
helm/
├── helmfile.yaml            every release, pinned, ordered, one `helmfile apply`
├── environments/prod/       the overlay every release inherits (registry, tags, tolerations)
├── scripts/check-charts.py  structural checks that run without a cluster
└── charts/<name>/{values.yaml,README.md}
```

## Why values-only

| Vendoring a chart | This |
|---|---|
| `helm pull && tar xf` into git | chart version pinned in `helmfile.yaml` |
| diff review is 4000 lines of upstream YAML | diff review is the 60 lines that differ |
| upgrade = re-vendor + re-diff | upgrade = bump one version string |
| you own the chart's bugs | upstream owns them; you own the values |

The trade is real: you cannot patch a chart bug in-place, you must override it or wait.
For infrastructure charts that trade is correct — the overrides here are exactly the
place where a fork would otherwise start.

## The releases

| Chart | Why it is in a production cluster | Notes |
|---|---|---|
| [`ingress-nginx`](charts/ingress-nginx) | one L7 entry, TLS termination, rate limits | the only component that must be up before anything is reachable |
| [`cert-manager`](charts/cert-manager) | certificate lifecycle from ClusterIssuer | staging issuer first, always |
| [`external-secrets`](charts/external-secrets) | secrets from Vault into ordinary Secrets | no plaintext in git, ever |
| [`vault`](charts/vault) | the secret store itself | **do not** run Raft on 1 replica and call it HA |
| [`kube-prometheus-stack`](charts/kube-prometheus-stack) | metrics, alerting, dashboards | the biggest values file here, and the biggest footgun |
| [`loki`](charts/loki) | logs next to the metrics in Grafana | single-binary mode is fine to ~50 GB/day |
| [`postgres`](charts/postgres) | CloudNativePG operator + a Cluster CR | the operator is the release; the database is a CR |
| [`cassandra`](charts/cassandra) | cass-operator + a CassandraDatacenter | rack awareness is the whole HA story |
| [`clickhouse`](charts/clickhouse) | Altinity operator + a ClickHouseInstallation | keeper is separate from the server |
| [`kafka`](charts/kafka) | Strimzi operator + a Kafka CR | KRaft, no ZooKeeper in 2026 |
| [`argocd`](charts/argocd) | GitOps delivery for everything else | HA needs 3 replicas of *each* controller, plus Redis |
| [`redis`](charts/redis) | cache + queues, sentinel | persistence on, `maxmemory-policy` stated |
| [`velero`](charts/velero) | cluster + PV backup into object storage | a backup that has never been restored is a rumour |

## Everything pulls from Nexus

The cluster has no route to the internet (see `kubernetes/kubespray`). Every release
therefore overrides its image registry:

| Upstream | Override | Example |
|---|---|---|
| Docker Hub (`docker.io/...`) | `nexus.lab.internal:5005` | ingress-nginx controller |
| `quay.io/...` | `nexus.lab.internal:5002` | prometheus, thanos |
| `ghcr.io/...` | `nexus.lab.internal:5003` | kube-state-metrics, argo |
| `registry.k8s.io/...` | `nexus.lab.internal:5001` | pause, metrics-server |

Charts spell this differently (`global.imageRegistry`, `image.registry`,
`image.repository` with a full path). `scripts/check-charts.py` asserts every
`values.yaml` contains a `nexus.lab.internal` reference, so a chart added without the
override fails the check instead of pulling from the internet at deploy time.

## Ordering, because some releases are load-bearing

`helmfile.yaml` applies in waves: CRDs and controllers first (cert-manager,
external-secrets, the operators), then the things that need them (everything with a
certificate, every Secret, every database CR), then the delivery layer (argocd) last —
argocd managing a chart that is still being installed is how you get a sync loop at
first boot.

## Verification: what was actually rendered

`helm lint` checks syntax; `helm template` runs the chart's real templates and — for
charts that ship a `values.schema.json` — validates every key against it. That is the
check that matters, and it found two bugs here:

| Bug | How it appeared | Fix |
|---|---|---|
| `crd.enabled` on cert-manager | schema: *Additional property crd is not allowed* | the key is `crds` (plural) |
| `version: 1.22.0` for cass-operator | *no chart version found* | the chart is `0.68.1`; the operator it ships is `1.33.1` — two different numbers |

12 of the 13 releases render against their upstream charts. `redis` is unrendered because
`charts.bitnami.com` is unreachable from the authoring environment; its values are
structurally checked but the schema was never exercised, and that is stated rather than
implied.

Two practical notes for templating offline:

```bash
# a chart that gates on cluster capabilities needs them declared
helm template t k8ssandra/cass-operator --version 0.68.1 \
  -f charts/cassandra/values.yaml --api-versions cert-manager.io/v1

# render the whole stack (needs every chart repo reachable, and a cluster for CRD lookups)
helmfile -e prod template | grep -c '^kind:'
```

## Upgrade discipline

| Rule | Why |
|---|---|
| pin `version` exactly, never a range | a chart upgrade is a cluster change, not a `helm upgrade` |
| read the chart's `UPGRADING.md` before a major bump | CRD changes are not applied by `helm upgrade` — you apply them by hand, first |
| `--atomic --wait` on every release | a failed release rolls back instead of leaving half a Deployment |
| back up before a stateful chart bump | etcd/CRD/PVC migrations are one-way |
| one release per `helmfile apply` when debugging | "the whole stack is broken" is a bad first signal |

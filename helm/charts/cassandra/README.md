# cassandra — cass-operator

**Chart:** `k8ssandra/cass-operator`. **Database:** `datacenter.yaml` (a
`CassandraDatacenter` CR) applied after the operator.

## Why an operator, and why rack awareness is the whole story

Cassandra's durability model is "replicate every write to N nodes across racks". In
Kubernetes the mapping is:

| Cassandra concept | Kubernetes |
|---|---|
| rack | `topology.kubernetes.io/zone` (or a node label you invent) |
| node | one pod + one PVC |
| replication factor | `CassandraDatacenter` `size` + keyspace RF ≤ number of racks |

If all three pods land on one node (or one zone), a **single failure loses data** no
matter what `replication_factor` says — the replicas are all in the same failure domain.
The operator will happily build that cluster for you; the `racks` and
`podAntiAffinity` settings in `datacenter.yaml` are what prevent it.

## Non-defaults

| Value | Why |
|---|---|
| `webhook.certificate.method: cert-manager` | the chart's self-signed cert is regenerated per upgrade, and the webhook then rejects CRs until its pod restarts |
| `k8ssandra.enabled: false` | the bundle pulls Stargate/Reaper/Medusa images and CPU you did not ask for |
| `clusterRole.create: true` | the operator watches Datacenters across namespaces |

## Upgrade and repair

- **A rolling restart is not an upgrade.** Cassandra majors need `nodetool drain` per
  node and a version-compatible SSTable format; the operator sequences it, but a mixed
  version cluster runs at the lowest common denominator.
- **Repair is not optional.** `nodetool repair` per node, weekly, or the cluster slowly
  diverges. Schedule it (a CronJob with `nodetool repair -pr`), and alert when it has not
  run in 8 days.

## Verify

```bash
kubectl -n cassandra get cassandradatacenter             # READY 3/3
kubectl -n cassandra get pods -o wide -l cassandra.datastax.com/cluster=main
# the two checks that matter: node status and ownership
kubectl -n cassandra exec main-default-sts-0 -c cassandra -- nodetool status
kubectl -n cassandra exec main-default-sts-0 -c cassandra -- nodetool describecluster  # Schema versions agree
```

# mongodb

**Chart:** `bitnami/mongodb` 16.4.5. **Architecture:** replica set (3 members).

## Why a replica set, and not a standalone

A single `mongod` cannot run multi-document transactions, serve change streams, or honour
`retryWrites` — all of which real applications rely on the moment they touch two documents
atomically. The Kubernetes version of that mistake is `architecture: standalone`: one pod, a
PVC, and an application that discovers the limitation during its first refund flow.

## What matters here

| Value | Why |
|---|---|
| `architecture: replicaset` | elections, transactions, change streams, retryable writes |
| `replicaCount: 3` | odd majority; 2 cannot lose one, 4 waste a pod |
| `podAntiAffinityPreset: hard` | two members on one node = one failure from losing quorum |
| `auth.existingSecret` | credentials from Vault, not from a chart-generated Secret nobody can rotate |
| `existingKeyfileSecret` | the generated keyfile lives only in the cluster; a rebuilt pod that loses it cannot rejoin |
| `persistence.keep: true` | `helm uninstall` must not delete the data |
| `extraFlags --wiredTigerCacheSizeGB` | WiredTiger defaults to ~50% of (RAM − 1 GiB); state it, so a limit change does not silently resize the cache |
| liveness = `tcpSocket`, readiness = `db.hello()` | a probe that needs credentials turns a wrong password into a CrashLoopBackOff |

## The failure modes

1. **`w:1` with a replica set.** Everything looks redundant and a failover still loses the last
   writes. The connection string must carry `w=majority`; the driver default is not that.
2. **Quorum loss on one node failure.** Three members with hard anti-affinity survive one. Three
   members without it can all land on one host — and then you have a single point of failure
   that *looks* replicated.
3. **PVC retention.** `keep: false` plus `helm uninstall` deletes the volumes. It is one flag.
4. **Oplog sizing.** A member that falls behind further than the oplog window needs a full
   resync; on a StatefulSet that is a very slow pod. Size the oplog for the longest tolerated
   outage, not for the default.
5. **Upgrade order.** Secondaries first (`rs.stepDown` moves the primary), never the primary
   first: a mixed-version set will not elect.

## Values vs the compose stack

| | `databases/cluster/mongodb` (compose) | this chart |
|---|---|---|
| members | 3 containers, keyfile on disk | 3 pods in a StatefulSet, keyfile in a Secret |
| auth | admin user created once by a script | `existingSecret` from Vault, chart-managed user |
| persistence | named volumes | PVCs with `keep: true` |
| failover | members vote | members vote (same protocol) |
| anti-affinity | not expressible in compose | `hard` preset — the real difference |

The protocol is identical; what Kubernetes adds is scheduling constraints and declarative
volume lifecycle. That is also why the compose stack cannot protect you from two members
landing on one host and this can.

## Verify

```bash
kubectl -n databases get statefulset mongodb          # 3/3 ready
kubectl -n databases exec mongodb-0 -- mongosh --quiet --eval \
  'const s=rs.status(); print(s.set, s.members.map(m=>m.name+"="+m.stateStr).join(" "))'
kubectl -n databases get pods -o wide                 # three different nodes, or anti-affinity is not working

# the durability question, asked properly
kubectl -n databases exec mongodb-0 -- mongosh -u root -p "$(kubectl -n databases get secret mongodb-auth -o jsonpath='{.data.mongodb-root-password}' | base64 -d)" --authenticationDatabase admin --quiet --eval \
  'printjson(db.getSiblingDB("app").t.insertOne({a:1},{writeConcern:{w:"majority",j:true}}))'
```

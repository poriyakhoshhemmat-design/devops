# kafka — Strimzi

**Chart:** `strimzi/strimzi-kafka-operator`. **Cluster:** `kafka.yaml` (a `Kafka` CR).

## Why Strimzi, and why KRaft

Kafka's HA is a replicated commit log: every partition has a leader and followers, and
the cluster needs a controller quorum to decide leadership. Strimzi derives all of that —
including the controller ensemble, the listener services and the rolling upgrade order —
from one CR.

**KRaft, not ZooKeeper.** ZooKeeper is being removed; a ZooKeeper-based cluster is a
migration debt from day one. `kafka.yaml` runs KRaft with a combined controller/broker
node because at 3 nodes that is the only sensible layout.

| Nodes | Layout | Survives |
|---|---|---|
| 3 | combined controller+broker, 3 controllers | 1 node loss |
| 4 | 3 controllers + 1 broker | 1 node loss, but no broker headroom |
| 6 | 3 controllers + 3 brokers | 1 loss + rolling restarts without under-replication |

## The settings that decide durability

| Setting | Value | Meaning |
|---|---|---|
| `replication.factor` | 3 | every record on 3 brokers |
| `min.insync.replicas` | 2 | a write with only 1 ack fails — **this** is what prevents data loss, and it must be < RF |
| `acks` (producer) | `all` | the producer side of the same deal; `acks=1` silently ignores `min.insync.replicas` |
| `unclean.leader.election.enable` | false | never promote an out-of-sync replica, even to restore availability |
| `auto.create.topics.enable` | false | a typo'd topic name should fail loudly, not create a 1-partition topic |
| `retention.bytes` | set per topic | an unbounded topic fills the disk and takes the cluster down |

## Operational facts

1. **A rolling restart is not an upgrade.** Change the `Kafka` CR's version and Strimzi
   rolls one broker at a time, waiting for under-replicated partitions to clear. If a
   partition is already under-replicated, the rollout stalls — fix the cluster first.
2. **`min.insync.replicas=2` with RF=3** is the only combination that gives you "a write
   that succeeded is on two brokers". With RF=3 and minISR=1 you have availability
   without durability and will not notice until a disk dies.
3. **Storage must be per-broker PVCs.** Kafka's data is the log; a pod without a PVC is a
   broker that rejoins empty and triggers a full re-replication storm.

## Verify

```bash
kubectl -n kafka get kafka                     # READY
kubectl -n kafka get pods -l strimzi.io/cluster=main
kubectl -n kafka exec main-kafka-0 -- bin/kafka-topics.sh --bootstrap-server localhost:9092 --describe --under-replicated-partitions
# empty output above = no under-replication. Then check ISR on a critical topic:
kubectl -n kafka exec main-kafka-0 -- bin/kafka-topics.sh --bootstrap-server localhost:9092 --describe --topic orders
```

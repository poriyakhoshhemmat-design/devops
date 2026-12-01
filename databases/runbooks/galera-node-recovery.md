# Galera node recovery

A Galera node that leaves the cluster either rejoins (IST, fast) or needs a full
SST (slow, resyncs everything). Both are normal; the danger is the third path —
bootstrapping a cluster that did not need it.

## Diagnose first

```bash
make galera-status
# per node: wsrep_cluster_status (Primary/non-Primary), wsrep_cluster_size,
# wsrep_local_state_comment (Synced/Joining/Donor/Desynced), queue, flow control
```

| Symptom | Meaning | Action |
|---|---|---|
| `state=Synced`, size 3 | healthy | nothing |
| `state=Joining`, gcache long enough | IST in progress | wait, watch `wsrep_local_recv_queue` |
| `state=Donor/Desynced` | node is serving SST to someone else | do not restart it |
| `non-Primary`, other two are `Primary` | this node lost the group | restart the node; it will rejoin |
| all nodes `non-Primary` | **cluster lost quorum** | see bootstrap below |
| `error: 1047 WSREP has not yet prepared node` | not joined yet | wait or force SST |

Check the error log inside the container: `docker exec mariadb-1 tail -50 /var/lib/mysql/error.log`.

## Rejoin with IST (default)

```bash
docker restart mariadb-1
# then watch it catch up
make galera-status
```

IST only works if the node's `gcache`/`gcomm` position is still covered. If you
see `Failed to prepare for incremental state transfer` or `IST failed`, expect SST.

## Rejoin with SST (full resync, node data is replaced)

```bash
# 1. pick a donor: the node with the shortest queue
# 2. stop the broken node
docker stop mariadb-2
# 3. wipe its data so it must request a full transfer, then start it
docker run --rm -v mariadb-galera_mariadb2_data:/data alpine sh -c 'rm -rf /data/*'
docker start mariadb-2
# 4. the other nodes will report "SST in progress" and briefly apply-throttle.
#    Expect the donor's flow control to pause writes during the transfer.
```

`wsrep_sst_method=mariabackup` (this repo) is online and blocks writes only
briefly at the end. `rsync` requires the donor to be read-only for the whole
copy — avoid it on a live cluster.

## Bootstrap (last resort, quorum lost)

Only when **all** nodes are `non-Primary` and you cannot get a majority back by
restarting them. Pick the node with the **most advanced** state: highest
`wsrep_last_committed` in the log, or the one that was up longest.

```bash
# 1. stop all nodes
docker stop mariadb-0 mariadb-1 mariadb-2

# 2. find the most advanced: check each log's last committed seqno
for n in mariadb-0 mariadb-1 mariadb-2; do
  echo "== $n"; docker start "$n"; sleep 5
  docker exec "$n" sh -c 'grep -o "last committed [0-9]*" /var/lib/mysql/error.log | tail -1' || true
  docker stop "$n"
done

# 3. bootstrap the winner (compose sets --wsrep-new-cluster on mariadb-0;
#    temporarily swap the flag to whichever node won)
docker start mariadb-0     # only the bootstrap node
make galera-status         # size 1, Primary, Synced

# 4. join the rest one at a time, waiting for Synced between each
docker start mariadb-1 && sleep 20 && make galera-status
docker start mariadb-2 && sleep 20 && make galera-status
```

**Bootstrap is a data decision.** Nodes left out of the bootstrap are wiped and
resynced: any transaction that existed only on them is gone. That is why the
"most advanced node" step is not optional.

## Two-datacentre layouts

Two nodes in DC-A plus one in DC-B: a DC-A failure leaves 1 vote, which is not a
majority of 3 — the survivor stops accepting writes. That is correct behaviour,
not a bug. Add `garbd` as a third voter in a neutral site:

```bash
garbd -a gcomm://mariadb-0,mariadb-1 -g galera -n arbiter-dc-b
```

## Post-recovery checks

```bash
make galera-status                       # size 3, all Synced, no flow control
docker exec mariadb-0 mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" \
  -e "SELECT @@wsrep_cluster_size, @@wsrep_cluster_status, @@wsrep_ready;"
# then a write on one node, read on another:
docker exec mariadb-0 mariadb -uapp -p"$MARIADB_PASSWORD" appdb -e "INSERT INTO drill VALUES (NOW());"
docker exec mariadb-2 mariadb -uapp -p"$MARIADB_PASSWORD" appdb -e "SELECT * FROM drill;"
```

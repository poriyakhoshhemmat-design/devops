# velero

**Chart:** `vmware-tanzu/velero` 8.1.0, S3 backend (Silo), CSI snapshots + node-agent
filesystem backup.

## What it does and does not replace

| Covers | Does not cover |
|---|---|
| Kubernetes objects in a namespace (Deployments, ConfigMaps, Secrets) | application-consistent database dumps — use the engine's own tool (`relational/`, `nosql/`, CNPG) |
| PVC contents via CSI snapshot or filesystem copy | etcd itself — that is `kubernetes/kubespray`'s etcd snapshots |
| cluster-scoped objects (CRDs, ClusterRoles) if asked | a whole-cluster rebuild: restore order matters |

Velero is the **namespace/PV** layer of a 3-layer backup story: etcd (cluster state),
the database's own dumps (consistency), Velero (everything else). A cluster with only
Velero cannot restore a database consistently.

## Non-defaults

| Value | Why |
|---|---|
| `backupStorageLocation.config.s3Url` | Silo is S3-compatible but not AWS; the endpoint is the only change needed |
| `s3ForcePathStyle: "true"` | bucket-in-path addressing; virtual-host style needs wildcard DNS |
| `features: EnableCSI` + `deployNodeAgent` | no cloud provider: CSI snapshots where supported, file-level backup where not |
| `credentials.useSecret` | the `cloud` credentials file comes from Vault, never from values |
| `defaultBackupTTL: 720h` | prunes the bucket as well as the API, so storage does not grow forever |
| `excludedNamespaces: kube-system` | restoring kube-system objects into a live cluster is how you brick it |

## The failure modes

1. **`BackupStorageLocation` Unavailable.** Velero installs, the schedule exists, and
   nothing is written — the status field is the only signal. Alert on
   `velero_backup_failure_total` and on the BSL phase, not on "the pod is running".
2. **Restore order.** Restoring a namespace with PVCs into a cluster without the
   StorageClass creates Pending PVCs that never heal. Restore cluster-scoped resources
   first (`--include-cluster-resources=true`), then the namespaces.
3. **Secrets in backups.** Velero backs up Secrets by default. The bucket is then a
   credential store — encrypt it at rest (`silo` SSE) and restrict the bucket policy to
   Velero's identity only.
4. **CSI snapshot vs filesystem.** A CSI snapshot restores instantly but needs the same
   driver; a filesystem backup is portable and slow (it tars the volume). Pick per volume
   class, not per cluster.

## The drill (the only proof)

```bash
# 1. what exists
velero backup get
velero backup describe daily-full-<timestamp> --details | head -40

# 2. restore into a scratch namespace, renaming
velero restore create --from-backup daily-full-<ts> \
  --namespace-mappings shop:shop-restore-test --include-namespaces shop

# 3. verify, then clean up
kubectl -n shop-restore-test get all,pvc
velero restore describe <restore-name>    # Status: Completed with 0 errors
```

If the restore reports `PartiallyFailed`, read the warnings: they are usually RBAC
(velero cannot read a resource type) or an unsupported CRD version, and both mean the
backup is less complete than the timestamp suggests.

# 07 — storage: the StatefulSet contract, expansion, snapshots

Stateless workloads can use `emptyDir`. Anything that must survive a restart needs a
PersistentVolume and a plan for what happens when that volume is full, slow, or on a
node that died.

## The three objects

| Object | Is | Fails as |
|---|---|---|
| **StorageClass** | a *provisioner* + parameters (the "how") | a PVC stays `Pending` forever; `kubectl describe pvc` is the only clue |
| **PVC** | a request ("8Gi, ReadWriteOnce, class X") | a request larger than any node's free disk never binds |
| **PV** | the actual volume (dynamic or static) | `Released` after a PVC delete, and not reusable until cleaned |

`volumeBindingMode` is the setting that matters most:

| Mode | Behaviour | Use |
|---|---|---|
| `Immediate` | provisions as soon as the PVC exists | cloud disks, shared storage |
| `WaitForFirstConsumer` | waits for the pod's node, then provisions there | **local disks and zonal volumes** — with `Immediate` a local PV can be provisioned on a node the pod can never run on |

## StatefulSet + volumeClaimTemplates

The template under `volumeClaimTemplates` creates one PVC **per replica**, named
`<volume>-<statefulset>-<ordinal>`. Three consequences:

1. **Deleting the StatefulSet does not delete the PVCs.** Data survives a `kubectl
   delete sts` — good. It also means a re-create with a different size silently reuses
   the old volume (the template is ignored for existing PVCs) — surprising.
2. **Scaling down does not delete PVCs either.** `shop-cache-2`'s volume stays after the
   replica is gone, holding disk until someone runs `kubectl delete pvc`.
3. **A StatefulSet cannot use a `deployment`-style shared volume** with RWO. Every
   replica gets its own.

## Expansion

```yaml
allowVolumeExpansion: true      # on the StorageClass
```

Then edit the PVC (`resources.requests.storage: 16Gi`) and the CSI driver grows the
volume. Two caveats that cost real outages:

- **Shrinking is impossible.** Not "discouraged" — the API rejects it, and the only way
  back is a new PVC and a copy.
- **Some drivers need the pod restarted** to pick up the new size (`fsResize` happens on
  next mount). A `kubectl describe pvc` showing `FileSystemResizePending` means exactly
  that.

## Snapshots

`VolumeSnapshotClass` + `VolumeSnapshot` (both CRDs from `external-snapshotter`). This is
what replaces "the backup is a `cp` of a mounted live filesystem", which is not a backup.
A snapshot is crash-consistent per volume, **not** application-consistent: for a database
you still quiesce it (or use the database's own backup tool — which is what
`relational/` does, and why `pgBackRest` exists).

## What to check before trusting a volume

```bash
kubectl get sc                                   # is the default class the one you think?
kubectl get pvc -n shop                          # anything Pending is a scheduling problem
kubectl describe pvc shop-cache-data-shop-cache-0 -n shop | tail -20   # events say why
kubectl get volumesnapshot -n shop               # readyToUse: true is the only good state
```

| Symptom | Cause |
|---|---|
| PVC `Pending`, no events | no default StorageClass — add the annotation `storageclass.kubernetes.io/is-default-class: "true"` |
| PVC `Pending` with "waiting for first consumer" | normal with `WaitForFirstConsumer`; it binds when a pod mounts it |
| pod `ContainerCreating` forever | the volume is attached to another node (RWO, and the old pod is still terminating) |
| `Multi-Attach error` | two pods on two nodes using one RWO volume — a Deployment, not a StatefulSet, with a shared claim |
| disk full but the volume shows free space | the app writes to the container filesystem (which is `readOnlyRootFilesystem` here, so it fails loudly instead) |

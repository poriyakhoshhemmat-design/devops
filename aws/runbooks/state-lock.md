# Runbook — a stuck state lock

**Trigger:** `Error: Error acquiring the state lock` / `ConditionalCheckFailedException`, and
nobody is running an apply.

---

## Why it happens

The DynamoDB lock is written before a plan/apply and deleted after. If the process is killed
(CI timeout, laptop lid, a `SIGKILL`, a network partition), the item stays — and every later
run refuses to start. That is the lock working correctly: it cannot tell "the operator's
laptop died" from "another apply is mid-flight".

**The dangerous version:** someone assumes it is stale, deletes it, and two applies
interleave. Terraform state is a single JSON object; two writers produce a state that matches
neither the code nor the infrastructure, and the recovery is a manual import of every resource.

## 1. Confirm nothing is running

```bash
# the lock item has the owner and the operation
aws dynamodb get-item --table-name tfstate-lock \
  --key '{"LockID":{"S":"<bucket>/aws/prod/terraform.tfstate-md5"}}' \
  --query 'Item.{Who:Info.S,When:Info.S,Op:Operation.S,Id:ID.S}' 2>/dev/null \
  || aws dynamodb scan --table-name tfstate-lock --max-items 5
```

```bash
# is the stated owner still doing anything? CI:
gh run list --workflow=terraform.yml --limit 5      # a queued/running run is REAL
# humans: ask in the channel. Do not guess - the cost of asking is zero
```

| Evidence | Conclusion |
|---|---|
| a running CI job with the same workspace | **wait**. Do not break it |
| the same human's session, still alive (`ps aux | grep tofu`) | wait, or ask them to cancel cleanly |
| no job, no session, lock older than the longest plausible apply (say 2 h) | likely stale — continue |

## 2. Break it, deliberately

```bash
# --force does not "fix" the state, it deletes the lock item and proceeds
tofu force-unlock <LOCK_ID>

# if that is unavailable, delete the item directly (same effect, more explicit)
aws dynamodb delete-item --table-name tfstate-lock \
  --key '{"LockID":{"S":"<bucket>/aws/prod/terraform.tfstate-md5"}}'
```

Then **immediately** verify that the state matches reality before changing anything:

```bash
tofu init -input=false          # confirm the backend is the expected bucket
tofu plan -var-file=prod.tfvars # a clean plan (no changes) proves nothing was half-applied
```

A plan that wants to recreate resources the lock was protecting is the signal that an apply
did partially run. In that case: **do not apply**. Read the plan, compare with the console,
and `tofu import` the resources that exist. This is the scenario the lock exists to prevent,
and it is recoverable only by reading.

## 3. Prevent the next one

| Cause | Fix |
|---|---|
| CI job timeout kills the apply | longer job timeout, and `-lock-timeout=5m` on plan/apply so a short wait rides over another run |
| laptop sleep during apply | run applies in CI, not on laptops |
| `Ctrl-C` during apply | the lock is released on SIGINT; only `SIGKILL`/power loss leaves it |
| two workspaces, one table | the lock key includes the state path, so this is fine unless the state path is the same |

```bash
# the flag that makes a legitimately-busy lock a wait instead of a failure
tofu apply -lock-timeout=10m plan.tfout
```

## 4. If the state is already inconsistent

The recovery order, cheapest first:

1. `tofu plan` and read the diff — sometimes only the `-/+ ` resources need a `tofu import`.
2. `tofu import <address> <id>` per resource that exists but is not in state.
3. `tofu state rm <address>` for a resource in state that no longer exists (after confirming
   it really is gone, not merely invisible to this credential).
4. Restore the previous state version from S3 object versioning — the last resort, and it
   loses everything applied since.

```bash
aws s3api list-object-versions --bucket <state-bucket> --prefix aws/prod/terraform.tfstate \
  --query 'Versions[].{V:VersionId,D:LastModified,S:Size}' --output table
```

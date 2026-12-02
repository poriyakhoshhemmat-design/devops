# Runbook — leaked service-account key

**Trigger:** a key file found in a repository, a build log, a laptop backup; an SCC
`CredentialAccess` finding; a service account calling APIs from an unexpected IP or ASN.

**The clock:** a leaked key is valid until it is deleted. Every minute it exists is a minute
someone can use it, and deleting the key is instant — so that happens first, before anything
else is investigated.

---

## 1. Disable the key (not delete — yet)

```bash
# which keys exist, and which are user-managed (the ones that can leak)
gcloud iam service-accounts keys list --iam-account=<sa>@<project>.iam.gserviceaccount.com \
  --managed-by=user --format='table(name.basename(),validAfterTime,validBeforeTime)'

# revoke by deleting the key: there is no "disable" for a service account key
gcloud iam service-accounts keys delete <KEY_ID> --iam-account=<sa>@<project>.iam.gserviceaccount.com
```

Deleting is irreversible and that is correct: you can always mint a new key during the
investigation if the service legitimately needs one — which it should not, per
`policies/org/01-disable-sa-key-creation.yaml`.

If the key belongs to a service account that a workload still needs, the fix is **not** a new
key. It is Workload Identity (GKE) or Workload Identity Federation (CI), and the incident is
the forcing function.

## 2. Find what it did, before it happened

```bash
# from the moment the key was created, oldest first
gcloud logging read \
  'protoPayload.authenticationInfo.principalEmail="<sa>@<project>.iam.gserviceaccount.com"' \
  --freshness=30d --order=asc --limit=200 \
  --format='table(timestamp,protoPayload.methodName,protoPayload.status.code)'

# the interesting subset: data access and IAM changes
gcloud logging read \
  'protoPayload.authenticationInfo.principalEmail="<sa>@<project>.iam.gserviceaccount.com"
   AND protoPayload.methodName:("GetObject" OR "SetIamPolicy" OR "CreateServiceAccountKey"
                                OR "AccessSecretVersion" OR "Instances.insert")' \
  --freshness=30d --format=json > evidence-<sa>.json
```

| What you find | Meaning |
|---|---|
| `storage.objects.get` from a new ASN | data may already be exfiltrated. Check volume: `sum(protoPayload.metadata)` or the bucket's usage metrics |
| `iam.serviceAccounts.createKey` | persistence: the attacker made their own key. List **all** keys and delete every one that is not accounted for |
| `SetIamPolicy` | escalation: read the policy diff, and check whether a new principal was added |
| `AccessSecretVersion` | every secret it read is compromised. Rotate all of them, not just the likely ones |
| nothing | the key was never used. Still rotate anything it *could* read |

## 3. Rotate what it could reach

The rule: **rotate by permission, not by evidence.** If the SA could read a secret, that secret
is compromised whether or not the logs show a read.

```bash
# 1. all secrets the SA had secretAccessor on
gcloud secrets list --format='value(name)' | while read -r s; do
  gcloud secrets get-iam-policy "$s" --format=json | grep -q "<sa>@<project>" && echo "$s"
done

# 2. add a new version, then destroy the old one after verification
gcloud secrets versions add <secret> --data-file=new-value.txt
gcloud secrets versions destroy <old-version> --secret=<secret>
```

Also: database passwords (rotate the user, not just the secret), TLS keys the SA could read,
webhook signing secrets, and any token it could mint (`serviceAccountTokenCreator`).

## 4. Verify the revocation

```bash
# from a machine that still has the (leaked) key file - this is the only real test
GOOGLE_APPLICATION_CREDENTIALS=leaked.json gcloud auth activate-service-account --key-file=leaked.json
#   expect: ERROR: (gcloud.auth.activate-service-account) There was a problem refreshing your
#           current auth tokens: invalid_grant: Invalid JWT Signature.
```

Then confirm no other key exists:

```bash
gcloud iam service-accounts keys list --iam-account=<sa>@<project>.iam.gserviceaccount.com \
  --managed-by=user --format='value(name)'     # must be empty
```

## 5. Close the door that let it out

| Where it leaked | Fix |
|---|---|
| a git repository | the key is in the history. Rotation is done; the history is a separate job (and the repo is public? assume it was scraped) |
| a CI variable | move to WIF, and audit every other variable in that project |
| a container image layer | the image is published; assume it was pulled |
| a laptop | disk encryption, and the key should never have been on a laptop |

## 6. Prevention, in the order it pays off

1. `iam.disableServiceAccountKeyCreation` enforced at the **org** (already in
   `policies/org/01`). This makes the incident impossible rather than unlikely.
2. WIF for every CI system, with an attribute condition naming the repo and ref.
3. Workload Identity for every GKE workload — a pod never sees a key.
4. An SCC/Event Threat Detection rule on `CreateServiceAccountKey` and on service-account use
   from a new ASN. The detection is what shortens the window from weeks to hours.
5. `roles/iam.serviceAccountTokenCreator` granted per SA, never on the project — it is the
   permission that turns any identity into any other.

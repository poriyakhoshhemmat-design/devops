# Field notes — what actually broke while building this, and what changed because of it

Every entry below is a real failure from building this repository: a command that failed, a
config that was rejected, a script that lied. They are kept because they are the most useful
part of the repo — a README tells you the shape of a thing, a field note tells you what it
does when you are tired.

Each one follows the same structure: **symptom → what it actually was → fix → the gate that
now catches it**, so the same mistake cannot return silently.

---

## 1. A CRITICAL finding was hiding in a "read-only" Role

**Symptom.** `trivy fs .` on the Kubernetes section reported 8 misconfigurations, one
CRITICAL: a `ClusterRole` named `cluster-viewer` with `resources: ["*"]`.

**What it was.** A viewer role that intended to grant read access to workloads, but `*`
includes `secrets`. Any ServiceAccount bound to it could read every Secret in the cluster.
This is the exact shape of the most common Kubernetes privilege bug: the role looks
harmless, the name says "viewer", and the blast radius is the whole cluster.

**Fix.** Rewrote `kubernetes/platform/rbac/team-rbac.yaml` with explicit resource lists, removed
`secrets` and `pods/exec` from the viewer role, and moved `pods/exec` into a separate
`debugger` role bound to nobody. Re-scan: 5 findings, CRITICAL **0**.

**Where it is now.** The corrected role is the reference example in
`kubernetes/manifests/rbac`: explicit resource lists, no `secrets`, and `pods/exec` on a role
bound to nobody.

---

## 2. cert-manager rejected its own documentation's key

**Symptom.** `helm template` against the real chart:
`values don't meet the specifications of the schema(s): (root): Additional property crd is
not allowed`.

**What it was.** I wrote `crd.enabled: true`. The chart uses **`crds`** (plural). `helm
lint` does not catch this — only the chart's `values.schema.json`, which `helm template`
enforces.

**Fix.** `crds: enabled: true`.

**Lesson.** `helm lint` checks the template; `helm template` checks your values against the
chart's `values.schema.json`. Only the second one catches a renamed key — so render the chart
before you trust the values file.

---

## 3. Pinning the appVersion instead of the chart version

**Symptom.** `Error: chart "cass-operator" matching 1.22.0 not found in k8ssandra index`.

**What it was.** I pinned `1.22.0`, which is the **operator** version inside the chart. The
chart itself is `0.68.1` and ships operator `1.33.1`. Two numbers, one of them in the
release notes, the other in the repository index.

**Fix.** Chart `0.68.1`, and the values file's comment now states both numbers so the next
person does not "correct" it back.

**Lesson.** A chart version and an operator version look the same and are not. Pin both, and
write both numbers in the comment — otherwise the next person "fixes" it back.

---

## 4. Three of my own kubeadm configs were invalid, and YAML said they were fine

**Symptom.** No symptom — the files parsed. Then `kubeadm config validate`:

```
strict decoding error: unknown field "discovery.timeout"
strict decoding error: unknown field "nodeRegistration.labels"
line 34: key "kubeletExtraArgs" already set in map
```

**What it was.** Writing v1beta4 configs from memory. In v1beta4: `discovery.timeout` moved
to `timeouts.discovery`, `nodeRegistration.labels` **does not exist** (labels go on after
join), and I had accidentally written `kubeletExtraArgs` twice. A YAML linter checks
syntax; it cannot know that a field was renamed between API versions.

**Fix.** All three corrections, and the docs now quote the v1beta3→v1beta4 `kubeletExtraArgs`
error verbatim, because it is the one everybody hits copying an old config:

```
json: cannot unmarshal object into Go struct field
NodeRegistrationOptions.nodeRegistration.kubeletExtraArgs of type []v1beta4.Arg
```

**Lesson.** Validate a kubeadm config with the kubeadm binary you will deploy, not with a YAML
parser. `kubeadm config validate --config <file>` takes seconds and knows the API version.

---

## 5. A port parser that read `{{ registry_host }}` as a port number

**Symptom.** `mirror-to-nexus.sh --dry-run` printed `skopeo copy ... :{{ registry_host }}`.

**What it was.** The offline inventory lines look like
`kube_image_repo: "{{ registry_host }}:5001"`. Parsing with `awk -F': *'` splits on **both**
colons, so the second field is the Go template, not `5001`. The script had "worked" because
I had only read its output once, on a line without a template.

**Fix.** Take the **last** `:PORT` on the line (`grep -oE ':[0-9]+$'`), and a header comment
explaining why the naive split fails.

**Lesson.** The same port table lives in three files (inventory, Nexus repository list, nginx
listeners). When you change one, change all three — the failure is a `skopeo copy` to a port
nothing is listening on.

---

## 6. Shellcheck was right and my `eval` was wrong

**Symptom.** `SC2294: eval negates the benefit of arrays`.

**What it was.** A helper that built a command string and `eval`'d it, to avoid repeating a
four-line `crictl exec etcdctl ...` invocation. It worked, and it was one quoting bug away
from running the wrong command with the cluster's keys.

**Fix.** Replaced with a plain conditional and a function taking `"$@"`.

**Lesson.** `shellcheck -S warning` over every script before it reaches a host. In six months
of writing these, every bug it found was real and none were style opinions.

---

## 7. SQL Server rejected a password that satisfied every documented rule

**Symptom.** `Password validation failed. The password does not meet the operating system
policy requirements` on `ChangeMe-App-Pass` — 18 characters, upper, lower, digit, symbol.

**What it was.** `CHECK_POLICY=ON` also enforces the Windows rule that the password must not
contain the **login name**. The login was `app`; the password contained `App`.

**Fix.** Renamed the password, and the gotcha is now a row in the MSSQL section's table plus
a comment in `relational/single-node/mssql/init/01-init.sql`.

**Where it is now.** The stack is started, not just modelled: `docker compose config` says the
file is coherent, and only `up` says the image agrees with the config.

---

## 8. A runbook told the operator to restore into a volume that does not exist

**Symptom.** Reading `relational/runbooks/restore-drill.md`: `docker run -v db-ha_mariadb2_data:...`
— and `docker volume ls` shows `mariadb-galera_mariadb2_data`.

**What it was.** The compose project name was pinned (`mariadb-galera`) precisely so that
moving directories would not orphan data — and then the runbooks were written against the
directory name, not the project name. The volume string was wrong in two runbooks.

**Fix.** Corrected both. The pinning decision was right; the prose around it was not.

**Lesson.** `docker compose config --format json` prints the real project and volume names.
Read them before you rename a directory, or the data stays on a volume nobody mounts.

---

## 9. A config checker that failed on a legitimate grok regex

**Symptom.** `FAIL config/logstash/pipeline/app.conf: unbalanced braces (57 vs 56)`.

**What it was.** The brace counter counted `\{` and `\}` inside a grok pattern
(`=~ /^\s*\{/`) as real braces. The config was correct; the **checker** was wrong.

**Fix.** Strip escaped braces (`\{`, `\}`) before counting. Returning rc=1 on a valid file
is worse than not checking, because it teaches people to ignore the checker.

**Lesson.** When a check reports something that is not wrong, fix the check. Exempting the
finding teaches everyone to ignore the output.

---

## 10. 403 from Docker Hub, and an image that could not be pulled at all

**Symptom.** `403 Forbidden` on `registry-1.docker.io/v2/library/postgres/manifests/16.4-alpine`;
later, `mcr.microsoft.com/mssql/server:2022-latest` stalling mid-layer on a connection reset.

**What it was.** Network, not configuration. Docker Hub rate-limits per IP, and the MSSQL
image is 2.2 GB over a flaky route.

**Fix.** Pulled from `public.ecr.aws/docker/library/*` and retagged locally; the MSSQL pull
ran in a retry loop with `--platform linux/amd64`. Both are recorded in the DB READMEs
because "works on my machine" is exactly the claim that should be qualified.

**Lesson.** Some claims cannot be checked in the environment you are in. Say which, in the
same breath as the rest — a repo that only lists what worked is not more trustworthy, it is
less.

---

## 11. 113 broken links, found a day late

**Symptom.** A pass over the markdown found `113 broken reference(s) in 64 file(s)` — every
one of them a relative link left behind by a rename.

**What it was.** Three directory renames during the build — `k8s-platform/` → `kubernetes/`,
`bootstrap/` → `kubeadm/`, `production/` → `manifests/` — plus a habit of writing
`scripts/<file>.sh` from inside a `docs/` directory (one `../` short). **Every one of those 113
was a link a reviewer would have clicked and found dead.** Three had already been fixed by
hand earlier in the session, which is the definition of luck, not process.

**Fix.** 37 off-by-one-dot references rewritten, 41 explicit corrections, 2 genuine
false positives added to an allowlist with a reason each. Now: **417 references across 145
markdown files resolve.**

**Lesson.** After a rename, grep the markdown for the old path before you push. Nothing else
finds a stale `](../old-name/)` link, and a dead link is how a reader concludes the repo is
abandoned.

---

## What this list is for

Ten of these eleven were found by a gate, not by re-reading. That is the whole argument of
this repository: **prose does not stay true on its own, and a claim is only as good as the
command that re-checks it.**

The one that was found by reading (#8) is the reminder that the gates are not complete — a
runbook is prose until someone runs it, and the only cure is the drill.

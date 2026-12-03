# Verification ledger — what was executed, what was only read

This repository makes claims. This page says, in one place, **how each one was checked** and
**which ones were not**, so a reader does not have to assemble that picture from 145
READMEs — and so nothing here can be mistaken for a run that never happened.

Three states, used everywhere below:

| State | Meaning |
|---|---|
| **executed** | a command ran, its output is quoted in the section README, and the gate is in `.gitlab-ci.yml` |
| **reviewed** | the config was written and structurally checked (YAML/JSON/Groovy/schema), but the service was never started — usually because the upstream is unreachable from the authoring environment |
| **blocked** | it needs infrastructure that does not exist here (a lab network, a Nexus, a cluster, a paid token). The script exits non-zero with a reason instead of reporting success |

Being explicit about **reviewed** and **blocked** is the point. A repo that claims
everything works is a repo whose claims are worth nothing.

## What was executed

| Section | Executed | Evidence |
|---|---|---|
| `relational/single-node` | all four engines started and queried: PostgreSQL 16.4, MySQL 8.4.13, MariaDB 11.4.14, SQL Server 2022 CU28 | `select version()` output in each README; a real dump + `RESTORE VERIFYONLY` on MSSQL; `docker compose config` on all 10 stacks |
| `nosql/single-node`, `nosql/cluster` | `docker compose config` on all four stacks; `shellcheck` on 7 scripts; the Helm values structurally checked | **not started**: the Redis and MongoDB images were not pulled in the authoring environment, so the configs are reviewed + model-validated, not run. The failover drills in both cluster READMEs (`redis-cli sentinel get-master-addr-by-name`, `rs.stepDown`) have not been executed here |
| `kubernetes/manifests` | `kubeconform -strict -kubernetes-version 1.31.0` | 36 resources in 6 files: **Valid 36, Invalid 0**; CRD set: 14 found, 4 valid, 10 skipped (no public schema) |
| `kubernetes/manifests` | every kustomization builds | 8 directories, `kustomize build` each |
| `kubernetes/kubeadm` | `kubeadm config validate` with the **real v1.31.4 binary** | 3/3 configs ok; the gate was proved non-vacuous with a deliberately wrong v1beta3 field, which it rejected |
| `kubernetes/kubespray` | `check-offline-contract.py` | 6 repos, 7 nginx listeners, 5 `*_image_repo` vars agree across three files |
| `kubernetes/kubespray` | `mirror-to-nexus.sh --dry-run` | prints the exact `skopeo copy` commands; port parsing bug found and fixed (see `field-notes.md`) |
| `helm/` | `helm template` against the **real upstream charts** | 12 of 14 releases render: ingress-nginx 20, cert-manager 53, external-secrets 31, kube-prometheus-stack 126, vault 21, cloudnative-pg 21, altinity 15, strimzi 20, velero 14, loki 18, argocd 66, cass-operator 14. `redis` and `mongodb` are **not** rendered — `charts.bitnami.com` is unreachable from here |
| `observability/prometheus-stack` | `promtool check config` + rules | 21 rules parse; compose config valid |
| `observability/zabbix` | 34 server parameters cross-checked against 7.0's documented set; `check-configs.py` | agent/compose consistency, API onboarding scripts dry-run |
| `observability/elk-stack` | `check-configs.py` (ILM, template, pipeline) | static only — see **blocked** below |
| `devsecops/sast` | `trivy fs .` (real run) | 8 misconfigurations → 1 CRITICAL (cluster-wide Secret read) → fixed → 5 findings, CRITICAL 0. Vulnerability DB was unavailable, and the script says so |
| `devsecops/dast` | scope matrix check, 61-rule threshold table, `zap-scan.sh` argument handling | 4/4 scope cases behave (refuse/pass) |
| `nexus/` | `check-groovy.py` | 15 `create` calls, 15 guarded; 4 `addRole`, 4 guarded |
| `aws/` | `tofu validate` (real AWS provider 5.100.0) on the composition and both modules; `check-policies.py`; `audit-terraform.sh`; `tofu fmt -check` | the modules are type-correct against the actual provider schema — the check that rejects a renamed attribute; 10 policy files pass the structural rules; the data tier provably has no default route |
| `gcp/` | `tofu validate` (real `google` provider 6.x) on the composition and the network module; `check-org-policies.py`; `tofu fmt -check` | same, plus: 6 org policy documents use known constraint ids and none of the critical ones is shipping in `dryRun` |
| `proxmox/` | `check-configs.sh` | 58 static checks over HA/firewall/PBS/WireGuard/storage configs |
| `infrastructure-as-code` | `ansible-playbook --syntax-check`, `tofu validate` | every playbook parses; terraform validates |
| whole repo | `shellcheck -S warning` | 65 scripts, **0 findings** |
| whole repo | `scripts/check-refs.py` | 648 references across 190 markdown files resolve — 113 were broken the first time it ran (see `field-notes.md` #11) |

## Reviewed only

| Section | Why it was not executed |
|---|---|
| `aws/` | **no AWS credentials exist in this environment, and nothing was applied to an account.** What ran: `tofu validate` against the real AWS provider v5.100.0 (composition + both modules), `tofu fmt -check`, `check-policies.py` on 10 policy files, `audit-terraform.sh`. `preflight.sh` exits 2 without the CLI/credentials rather than reporting ok |
| `gcp/` | same: no credentials, no project. What ran: `tofu validate` against the real `google` provider v6.x, `tofu fmt -check`, `check-org-policies.py` on 6 org policy documents. The org policies have never been attached to an organisation, so their *effect* is unproven — only their shape |
| `observability/elk-stack` | `docker.elastic.co` is unreachable from here (`dial tcp 34.56.16.77:443: i/o timeout`). The stack has **never started**. Every claim in that section is config review plus structural checks; the README says so at the top |
| `helm/charts/redis` | `charts.bitnami.com` unreachable → its `values.schema.json` was never exercised. Structurally checked by `check-charts.py` only |
| `helm/helmfile.yaml` | `helmfile` renders the whole set at once; the individual releases were rendered instead. The file is checked for pins, ordering and orphans, not executed |
| `object-storage/silo` | needs two sites and a KMS. Scripts have `--dry-run` paths and were reviewed; nothing was started |
| `nexus/` | needs a Nexus instance (Java, storage, TLS). Provisioning is Groovy, statically checked |
| `proxmox/` | needs a cluster. Configs are the artefact; `check-configs.sh` proves they are internally consistent |
| `proxmox/wireguard` | needs two endpoints. Keys are placeholders by design (never a private key in git) |
| `ci-templates/` | needs a GitLab instance with runners. YAML shape, `spec:inputs` and `bash -n` are checked |

## Blocked, with the exact blocker

| What | Blocker | How the tooling behaves |
|---|---|---|
| `kubeadm init` / `join` | no cluster; this host is a single container, not 3 control planes | scripts refuse before touching anything; `kubeadm config validate` is the executable part |
| Nexus-backed pulls (`kubernetes/`, `helm/`) | `nexus.lab.internal` does not resolve here | `verify-offline.sh` exits **2**, `mirror-to-nexus.sh` prints a dry run |
| Ansible against hosts | no inventory targets | `--syntax-check` only, which is stated |
| Snyk / SonarQube | no token, no server | `snyk-scan.sh` and `sonar-scan.sh` exit **2** with the reason; never a fake "0 issues" |
| DAST | no authorised target | `zap-scan.sh` exits 4 on a scope refusal; passive-only by default |
| Vault / ArgoCD / cert-manager runtime | no cluster | rendered, not run |
| Docker Hub pulls | `403 Forbidden` on `registry-1.docker.io` | images pulled from `public.ecr.aws/docker/library/*` and retagged; noted in the DB READMEs |
| Trivy CVE database | `mirror.gcr.io` 403, ghcr.io too slow | scans run in *secret+misconfig only* mode and print: `DEPENDENCY CVEs WERE NOT SCANNED` |

## How to re-verify any of this

```bash
python3 scripts/check-refs.py                 # doc links
shellcheck -S warning $(git ls-files '*.sh')  # all scripts
helm/scripts/check-charts.py                  # chart values, pins, ordering
kubernetes/kubespray/scripts/check-offline-contract.py
kubeconform -strict -kubernetes-version 1.31.0 kubernetes/manifests/*/*.yaml
kubeadm config validate --config kubernetes/kubeadm/config/init-config.yaml
```

Or push: `.gitlab-ci.yml` runs the ones that do not need a cluster or a private network on
every commit, and marks the rest `allow_failure` with a comment saying why — rather than
deleting a gate that cannot run on a shared runner.

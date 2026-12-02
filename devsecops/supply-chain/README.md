# supply-chain — prove what you shipped, and who built it

Scanning an image answers "was it vulnerable *now*". It does not answer the two
questions that matter six months later:

1. **What is inside it?** (SBOM — answers "are we affected by CVE-2026-XXXX?" without
   rebuilding)
2. **Who built it, and has it been modified since?** (signature + provenance)

Without both, a registry is a directory of opaque blobs that anyone with push access can
replace.

```
build ──▶ syft ──▶ sbom.cdx.json ──┐
                                   ├──▶ cosign sign     ──▶ registry: signature next to digest
                                   └──▶ cosign attest   ──▶ registry: SLSA provenance
                                        Kyverno verifyImages ──▶ admit or reject
```

## The four artefacts, and where each lives

| Artefact | Produced by | Stored | Answers |
|---|---|---|---|
| image **digest** | build (immutable) | registry | "which bytes?" |
| **SBOM** (CycloneDX) | syft | CI artefact + next to the release | "what is in it?" |
| **signature** | cosign keyless | registry (`sha256:...sig`) | "who vouched?" |
| **attestation** (provenance) | cosign attest | registry (`...att`) | "built from which commit, by which pipeline?" |

## Keyless, not a key in a variable

| | keyless (OIDC) | key pair in CI |
|---|---|---|
| where the identity comes from | the CI job's OIDC token — minted per run | a long-lived private key in a masked variable |
| what verification checks | certificate **identity + issuer** (e.g. this GitLab project, gitlab.com) | "signed by this public key" — true for anyone who ever had the key |
| rotation | none needed | rotate, distribute, hope nobody kept a copy |
| audit | the signature is in Rekor, publicly | a private key with no public record |

Verification therefore names the **builder**, not the tool:

```bash
cosign verify ghcr.io/example/shop-api@sha256:... \
  --certificate-identity-regexp 'https://gitlab.com/poriyakhoshhemmat-design/devops//.*' \
  --certificate-oidc-issuer https://gitlab.com
```

A key-based setup cannot express that, which is why `policy/kyverno-policies.yaml` uses
the `keyless` attestor with both fields.

## What to keep, and for how long

| Item | Retention | Reason |
|---|---|---|
| SBOM | life of the deployment + 1 year | a CVE lands long after the release |
| signature/attestation | life of the image | verification must keep working |
| scan report (JSON) | 90 days | triage and trend, not forensics |
| provenance | life of the image | "was this built by our pipeline" is a compliance question |

## The gaps, stated

| Gap | Reality |
|---|---|
| an SBOM is only as good as the scanner | it lists package versions; a statically compiled binary with vendored code is under-described |
| signature ≠ safe | it proves origin, not that the content is vulnerability-free — that is Trivy's job |
| Rekor is public | signing with keyless publishes the digest and identity; some orgs need a private log |
| `failurePolicy: Fail` can block deploys | if Kyverno is down and the webhook policy is Fail, nothing deploys. Two replicas and a narrow `matchConditions` are not optional |

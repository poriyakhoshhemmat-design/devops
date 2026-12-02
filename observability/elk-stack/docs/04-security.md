# 04 — security: enrolment, TLS, roles, and the lab/production line

Elasticsearch 8 turns security **on** by default and generates certificates on first
boot. That is good news, and it is also where most "ELK is hard" stories come from: the
default is a TLS-enabled cluster whose clients all need a CA. This repository makes one
deliberate lab compromise and documents exactly how to undo it.

## The lab setting (and what it costs)

| Setting | Lab (here) | Production |
|---|---|---|
| `xpack.security.enabled` | `true` | `true` — never false |
| `xpack.security.http.ssl.enabled` | **`false`** | `true` + `keystore.path: certs/http.p12` |
| `xpack.security.transport.ssl.enabled` | `false` (single node) | `true`, `verification_mode: certificate` |
| authentication | basic (`elastic` + per-service users) | basic or SAML/OIDC via Kibana |
| network exposure | 127.0.0.1 only | reverse proxy + TLS, never a public 9200 |

The compromise is exactly one thing: HTTP traffic between the client and ES is not
encrypted. That is acceptable *only* because the port is bound to loopback and the
cluster is a lab. Basic auth over cleartext on a shared network is a credential leak,
not a configuration detail.

## Users: four, not one

| User | Purpose | Where the password lives |
|---|---|---|
| `elastic` | superuser, **break-glass only** | `.env`, and a password manager |
| `kibana_system` | Kibana's service account | `.env` + set via API by `../scripts/bootstrap.sh` |
| `logstash_internal` | Logstash writes to the data streams | created by `bootstrap.sh` with role `logstash_writer` |
| `logstash_system` | Logstash's own monitoring (built in) | auto-managed |

The Logstash output in `../config/logstash/pipeline/app.conf` uses `elastic` so the lab
works with zero setup; **production must use `logstash_internal`**, whose role grants
only `create`/`create_doc`/`index` on the specific data streams plus ILM read. A
Logstash that authenticates as `elastic` can delete every index in the cluster.

```bash
# create the write user + role (bootstrap.sh does this idempotently)
curl -u elastic:$ELASTIC_PASSWORD -X PUT localhost:9200/_security/role/logstash_writer -H 'Content-Type: application/json' -d '{
  "cluster": ["monitor", "manage_ilm", "manage_index_templates", "read_ilm"],
  "indices": [{"names": ["logs-*-*"], "privileges": ["create", "create_doc", "index", "write"], "allow_restricted_indices": false}]
}'
```

## API keys instead of passwords for applications

Anything that is not a human should use an API key: revocable, scoped, and no password
on a config file.

```bash
curl -u elastic:$ELASTIC_PASSWORD -X POST localhost:9200/_security/api_key -H 'Content-Type: application/json' -d '{
  "name": "app-01-logs",
  "role_descriptors": {
    "logs_writer": {
      "indices": [{"names": ["logs-app-*"], "privileges": ["create_doc", "auto_configure"]}]
    }
  },
  "expiration": "90d"
}'
# -> {"id": "...", "api_key": "...", "encoded": "..."}   <- "encoded" is what the client sends
```

The API key is set once and expires; a leaked password lives until somebody remembers.
Rotation is `POST /_security/api_key/_invalidate` plus a new key — no service restart.

## Kibana: spaces, roles, and the dashboard nobody should edit

| Concept | Use |
|---|---|
| **role** | what data you see (`logs-app-*`, all logs, audit only) |
| **space** | what UI you see (a per-team space prevents 200 dashboards in one list) |
| **saved-object permissions** | edit vs read-only: most users should be read-only |
| **anonymous access** | off (default). A public dashboard is a public data export |

A minimal read-only analyst role:

```json
PUT /_security/role/logs_viewer
{ "indices": [{"names": ["logs-*", ".kibana*"], "privileges": ["read", "view_index_metadata"]}],
  "applications": [{"application": "kibana-.kibana", "privileges": ["read"], "resources": ["*"]}] }
```

## TLS, when you turn it on

```yaml
xpack.security.http.ssl.enabled: true
xpack.security.http.ssl.keystore.path: certs/http.p12
xpack.security.transport.ssl.enabled: true
xpack.security.transport.ssl.keystore.path: certs/transport.p12
xpack.security.transport.ssl.truststore.path: certs/transport.p12
xpack.security.transport.ssl.verification_mode: certificate
```

| Client | What it needs |
|---|---|
| `curl` | `--cacert http_ca.crt` (the image prints how to copy it on first boot) |
| Kibana | `ELASTICSEARCH_SSL_CERTIFICATEAUTHORITIES` pointing at the CA |
| Logstash | `ssl_certificate_authorities` + https hosts |
| Filebeat → Logstash | a separate TLS layer on 5044 (`ssl.enabled: true`, certs) |

Two mistakes worth naming: mounting the same certificate into every container from a
`certs/` directory that is in git, and using `verification_mode: none` "temporarily".
The first leaks the private key; the second silently disables the security you paid the
complexity for.

## Snapshot repository credentials

The snapshot repository is a mounted path here, so it needs no credentials — but the
production version is S3, and its keys live in the **keystore**, not in
`elasticsearch.yml`:

```bash
docker compose exec elasticsearch bin/elasticsearch-keystore add s3.client.default.access_key
docker compose exec elasticsearch bin/elasticsearch-keystore add s3.client.default.secret_key
```

A repository registered with credentials in the config file is a credential in git.

## Audit logging

`xpack.security.audit.enabled: true` writes access events (authentication, index access,
permission denials) to a dedicated index. It is the answer to "who deleted the index",
and it roughly doubles the ingest volume of *security* events — which is why it is its
own data stream with its own retention, not a field on application logs.

## Checklist before exposing Kibana to a team

- [ ] `elastic` password not shared; per-person accounts in Kibana
- [ ] `kibana_system` password set via API (not just the env var)
- [ ] Logstash writes as `logstash_internal`, not `elastic`
- [ ] HTTP TLS on, reverse proxy with a real certificate
- [ ] anonymous access off, roles scoped to `logs-<team>-*`
- [ ] API keys for services, 90-day expiry
- [ ] snapshot repository configured and **restored once**
- [ ] audit logging on, 1-year retention for the audit stream

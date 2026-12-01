# 06 — Access, identity and hardening

Proxmox ships permissive by default: `root@pam` over SSH with a password, a
self-signed certificate, and every API token able to do everything its user can.
This document is the model and the order to change it in.

## Identity model

```
realm (where the identity lives)
├── pam      → Linux system users (root, ops)      ← has a shell
├── pve      → internal PVE users                  ← no shell, UI/API only
├── ldap / ad→ directory                         ← central offboarding
└── openid   → OIDC provider (Keycloak, Authentik)

principal
├── user         ops@ldap
├── token        automation@pve!ci            (no password, its own privileges)
└── group        platform-team

ACL entry = path (/vms/100, /storage/local-zfs, /pool/prod) + role + propagate
role      = set of privileges (PVEAdmin, PVEVMAdmin, PVEAuditor, custom)
pool      = named collection of guests, so permissions scale with nouns, not IDs
```

```bash
pveum realm add lab-ldap --type ldap --server1 ldaps://dc1.lab.internal --base-dn ou=people,dc=lab,dc=internal --user-attr uid --bind-dn cn=svc-pve,ou=svc,dc=lab,dc=internal
pveum group add platform --comment "platform engineers"
pveum user add ops@lab-ldap --groups platform
pveum role add PVEVMOperator -privs "VM.Audit VM.PowerMgmt VM.Console VM.Monitor"
pveum acl modify /pool/prod --groups platform --roles PVEVMAdmin
```

| Role | Intended holder | Notes |
|---|---|---|
| `PVEAdmin` | platform team | everything except changing permissions on itself |
| `PVEVMAdmin` | app teams | full control of guests, no storage/cluster changes |
| `PVEVMOperator` | on-call, dashboards | power + console + audit, no config |
| `PVEAuditor` | monitoring, auditors | read-only everywhere |
| custom | automation | start from the minimum, add one privilege at a time |

Two habits that prevent most access incidents:

- **Grant on pools, not on VM IDs.** `/pool/prod` survives new guests; `/vms/100`
  does not, and nobody remembers to revoke the old one.
- **`propagate 1` is a decision.** A non-propagating ACL on a pool applies only to
  the pool object itself — this is how people end up with "I gave them access but
  they see nothing".

## API tokens instead of passwords

```bash
pveum user token add automation@pve ci --privsep 1 --expire 2027-01-01
# prints the secret ONCE - store it in your secret manager, not in a repo
```

| Setting | Recommendation | Why |
|---|---|---|
| `--privsep 1` | always | the token gets *only* the token's ACLs, not the user's |
| `--expire` | set it | a forgotten token is a permanent credential |
| token ACL | narrowest pool/path | `PVEVMAdmin` on `/pool/prod` is enough for a deploy bot |
| comment | who/why | `pveum user token list automation@pve` should be self-explanatory |

`pvesh` and the API both accept `PVEAPIToken=user@realm!tokenid=secret`. That
string in a CI variable is the single most common leak: prefer a file-variable and
`Authorization: $(cat token)` in the job.

## Two-factor and the root account

- Enable TOTP or WebAuthn per user (`Datacenter → Permissions → Two Factor`), then
  add a **recovery key** and store it offline.
- `root@pam` cannot be deleted; keep it for console/emergency only, with SSH
  restricted to a jump host and `PermitRootLogin prohibit-password`.
- Better: create `admin@lab-ldap` with `PVEAdmin` for daily work, and leave
  `root@pam` unused. When the directory is down you still have console access.
- Enforce 2FA for `PVEAdmin` holders. There is no global "require 2FA" switch —
  policy lives in the directory (e.g. a Keycloak conditional flow).

## Certificates

Default is a self-signed cert per node — browsers warn, automation needs
`--insecure`, and nobody notices when it expires.

| Option | How | Caveat |
|---|---|---|
| ACME HTTP-01 | `pvenode acme account register`, then `pvenode acme cert order` | needs port 80 reachable per node, or a proxy that answers `/.well-known/acme-challenge` |
| ACME DNS-01 | supported via plugins (Cloudflare, Route53, …) | best for private nodes; no inbound exposure |
| Custom cert | copy key+cert to `/etc/pve/local/pveproxy-ssl.pem` + `.key` | your job to renew; `pveproxy` restart required |

```bash
pvenode acme plugin add dns cloudflare --api CF --data "CF_Token=$CF_TOKEN"
pvenode config set --acme domains=pve1.lab.internal
pvenode acme cert order
systemctl restart pveproxy
```

Note the node **must** have a DNS name that matches the certificate; clients hit
`https://pve1.lab.internal:8006`, not an IP.

## Firewall: the order that does not lock you out

1. Add IPSets first (management ranges, cluster IPs, monitoring).
2. Add an allow rule for `8006/tcp` and your SSH source at **datacenter** level.
3. `enable: 1` at datacenter level (still allow-by-default until a node/VM policy
   says otherwise).
4. Add node-level rules, verify from a second session **before** closing the first.
5. Only then add VM-level policies, starting with a group for the DMZ.

```ini
# config/firewall/cluster.fw (excerpt)
[OPTIONS]
enable: 1

[IPSET management]
10.40.10.0/24
203.0.113.10

[group pve-core]
IN ACCEPT -source +management -p tcp -dport 8006
IN SSH(ACCEPT) -source +management
```

Two PVE-specific details:

- The PVE firewall is **stateful per guest interface** and protects guests, not
  just the host. `firewall=1` on a NIC plus a VM-level rule set is how you build
  an east-west policy; without it, guest-to-guest traffic is wide open inside a VLAN.
- **`IPFilter`** (anti-spoofing) on the guest NIC drops packets whose source IP is
  not in the allowed list — enable it for DMZ guests so a compromised VM cannot
  impersonate its neighbours.

## Hardening checklist

- [ ] `root@pam`: SSH keys only, restricted to jump host; UI login unused
- [ ] daily admin identity from LDAP/AD + 2FA + recovery key stored offline
- [ ] API tokens: `privsep 1`, expiry date, ACL on a pool, documented owner
- [ ] no `root` password login, `PermitRootLogin prohibit-password`, `PasswordAuthentication no`
- [ ] ACME or managed cert per node; expiry alerts (see `07-operations.md`)
- [ ] datacenter firewall enabled with management IPSet; SSH/8006 allowed only from it
- [ ] `fwbr` on every VM NIC in the DMZ; `IPFilter` on DMZ guests
- [ ] guests: qemu-guest-agent, no `cache=unsafe`, no privileged LXC without a reason
- [ ] PBS: encryption key stored offline; API token used for PVE→PBS, not root password
- [ ] `/etc/pve` file-level backup job (`vzdump --mode files`) scheduled — the cluster
      config is not in any VM backup
- [ ] audit trail: remote syslog (`rsyslog` to the log host), task log retention

## What to log and alert on

| Event | Where | Why it matters |
|---|---|---|
| failed logins | `journalctl -u pveproxy`, auth log | brute force against 8006 |
| privilege changes | `/var/log/pve/tasks`, syslog audit | silent `PVEAdmin` grants |
| API token usage | `pveproxy` access log | a token used from an unexpected IP |
| firewall drops | `pve-firewall` log | misconfiguration vs attack |
| ACME renewals | `pvenode acme cert order` task log | expiry without warning |
| PBS task failures | PBS task log / sync job | a backup that stopped three weeks ago |

# 01 — architecture: what actually does the work

```
                    ┌─────────────────────────────────────────────────┐
   passive checks   │ zabbix-server                                   │
   server ──10050──▶│  poller (agent.get)   poller (snmp.get)         │
                    │  trapper (active agents, sender, proxies)       │
   active checks    │  preprocessors  LLD   timer  escalator  alerter │
   agent ──10051──▶ └───────────────┬─────────────────────────────────┘
                                    │ SQL (write-heavy)
                              ┌─────▼─────┐        ┌──────────────┐
                              │ PostgreSQL│◀───────│ web (PHP)    │◀── browser :8080
                              │ history   │  read  │  reads only  │
                              │ trends    │        └──────────────┘
                              │ config    │
                              └───────────┘
```

## The five processes that matter

| Process | Job | Symptom when starved |
|---|---|---|
| **poller** | connects to an agent/SNMP device and asks a question | queue grows, values arrive late, graphs look "delayed" |
| **trapper** | accepts data pushed in (active agent, `zabbix_sender`, proxy) | active agents disconnect, "cannot send data" on the host |
| **preprocessor** | transforms a value (JSONPath, regex, JavaScript) before storage | *every* item's values stall, not just the complex one |
| **escalator** | walks action escalation steps and sends the next notification | alerts fire once and never escalate |
| **alerter** | runs the media type (webhook, script, email) | pages sit in the queue; the trigger is fine |

The alerter and escalator are the two nobody monitors, and the two that make an
"alerting is broken" ticket. Both are visible in *Reports → Action log*.

## Passive vs active checks — pick deliberately

| | passive | active |
|---|---|---|
| who connects | server → agent:10050 | agent → server:10051 |
| firewall | inbound rule on every monitored host | outbound only |
| NAT / remote sites | impossible without a proxy | works |
| server knows host first? | yes, host must exist | no — autoregistration can create it |
| load | server holds a connection per poll | agent decides when to send |
| where it breaks | `Server=` allowlist on the agent | `Hostname=` mismatch with the server |

**The default for anything crossing a firewall is active.** A passive agent behind
NAT produces the most confusing Zabbix error there is: the host is *monitored* and
*not supported*, forever.

## The database is the system's ceiling

Zabbix writes one row per value into `history*` tables (or a hypertable with
TimescaleDB) and one row per hour into `trends*`. Everything else — polling, triggers,
the UI — is comparatively cheap.

| Number | Where to find it | What it means |
|---|---|---|
| **NVPS** (new values per second) | *Reports → System information* | the write rate; size the DB for 3x it |
| queue | same page, "Zabbix server" widget | values waiting for the DB; a queue that only grows = DB or housekeeping |
| history table size | `pg_total_relation_size('history_uint')` | the real disk consumer |
| housekeeping duration | server log, `housekeeper` lines | if it runs longer than the hour, reality has already won |

Three levers, in order of effect:

1. **Collection interval.** 60 s instead of 30 s halves the write rate and changes
   nothing about what you can detect. Most templates default to 60 s for a reason.
2. **Retention.** 90 d of history + 365 d of trends is enough for capacity planning;
   3 years of raw history is a data-hoarding decision, not monitoring.
3. **TimescaleDB.** Compresses history 10–20x and makes retention a policy instead of
   a delete loop. This is the answer above ~1000 NVPS.

## Where the proxy fits

A proxy is a local buffer + poller for a remote site. It holds a compressed copy of
the configuration, polls locally, and forwards values to the server when the WAN
allows. It is the correct answer for:

- a branch office with 200 ms latency,
- a site behind NAT where inbound is impossible,
- a DMZ that must not reach the monitoring server directly.

It is **not** a load-balancer for pollers, and it does not evaluate triggers — the
server does, when the values arrive. A proxy that cannot reach the server buffers
(compressed) and then bursts; size its disk for that, and alert on
`proxy last seen > 5 min`, or you will discover the gap during a postmortem.

## TLS reality

| Hop | What to use | Why |
|---|---|---|
| agent ↔ server | **PSK** per host | no CA infrastructure, one secret per host, rotates by editing one field |
| proxy ↔ server | certificate | a proxy authenticates *as* a proxy; a PSK per proxy is fine but certs scale better |
| browser ↔ web | TLS at the reverse proxy (nginx) | the PHP container should not terminate TLS |
| web ↔ DB | local socket / private network | do not expose 5432 |

`TLSConnect` (outbound) and `TLSAccept` (inbound) are separate switches on both
server and agent, and both must permit the scheme — a mismatch yields
"connection of type ... is not allowed" in the agent log, not a TLS error.

## Ports and the one-way rule

| Port | Direction | Who initiates |
|---|---|---|
| 10051/tcp | server ← agents, proxies, sender | monitored side |
| 10050/tcp | server → agents | server |
| 8080/tcp | browser → web | operator |
| 5432/tcp | server/web → DB | internal only |

The 10051 rule is the useful one: open it **to the server only** from the management
network, and no monitored host ever needs an inbound rule.

# 04 — alerting, escalation, and one pager

Zabbix's alerting is a **workflow engine**: triggers → actions → operations →
escalation steps → media types. That is strictly more than Alertmanager does (it can
page three people in sequence, and acknowledge), and it is also how a team ends up with
duplicate pages when Prometheus also alerts on the same thing.

The rule in this repository:

> **Prometheus alerts on service SLIs. Zabbix alerts on infrastructure it owns
> (network, hardware, SNMP, agent availability). Alertmanager is the single router.**

Zabbix still runs the trigger logic and the acknowledgement workflow; the *page*
goes out through Alertmanager so there is one dedupe/inhibit/silence model.

```
trigger (High/Critical)  ──▶ action ──▶ operation: webhook media type ──▶ Alertmanager ──▶ page
                              │
                              └──▶ operation: email (no page, digest only)
```

## Severity mapping (do not invent a new scale)

| Zabbix severity | Alertmanager `severity` label | Pages? |
|---|---|---|
| Disaster | critical | yes, immediately |
| High | warning | yes, during business hours + on-call hours |
| Average | info | ticket, no page |
| Warning | info | dashboard only |
| Information | none | never leaves Zabbix |

Anything that cannot be acted on at 03:00 does not deserve `Disaster`. The fastest way
to make a monitoring system ignored is to page on `Average`.

## The webhook that removes the duplicate pager

Media type: **Webhook** (Zabbix 7.0), parameters:

| Parameter | Value |
|---|---|
| `alert_url` | `http://alertmanager:9093/api/v2/alerts` |
| `alert_subject` | `{EVENT.NAME}` |
| `alert_message` | `{EVENT.OPDATA}` |
| `severity` | mapped from `{EVENT.SEVERITY}` — see the script below |
| `host` | `{HOST.NAME}` |
| `tags` | `{EVENT.TAGS}` |

The webhook script (JavaScript, run inside the server) builds the Alertmanager payload:

```js
var sevMap = {
  "Disaster": "critical", "High": "warning", "Average": "info",
  "Warning": "info", "Information": "none"
};
var payload = [{
  labels: {
    alertname: "zabbix:" + value.event_name,
    severity: sevMap[value.severity] || "info",
    instance: value.host,
    source: "zabbix",
    // carry Zabbix tags through so Alertmanager routes can match them
    service: (value.tags.match(/service:([^,\s]+)/) || [])[1] || "unknown"
  },
  annotations: {
    summary: value.event_name + " on " + value.host,
    description: value.alert_message || ""
  },
  generatorURL: "http://zabbix:8080/tr_events.php?triggerid=" + value.event_id
}];
var req = new HttpRequest();
req.addHeader("Content-Type: application/json");
req.post(value.alert_url, JSON.stringify(payload));
return {success: req.getStatus() >= 200 && req.getStatus() < 300,
        error: req.getStatus() === 202 ? "" : "HTTP " + req.getStatus()};
```

`202 Accepted` is Alertmanager's success code — a webhook that treats anything but 200
as failure will retry forever on a working endpoint.

Recovery: `{EVENT.RECOVERY.STATUS}` → post the same labels with `endsAt` set (Alertmanager
closes the alert). Without that, alerts stay open until someone silences them.

## Escalation steps that are worth the configuration

| Step | Delay | Who | Why |
|---|---|---|---|
| 1 | 0 | on-call webhook (Alertmanager → rotation) | first responder is a rotation, not a person |
| 2 | 15 min | team lead (email + webhook) | 15 min is the point where "maybe they are in a tunnel" stops being plausible |
| 3 | 30 min | manager (email only) | escalation of *awareness*, not of action |
| 4 | 60 min | service owner | the person who wrote it gets a say at the hour mark |

Two settings people miss:

- **"Escalation period"** — after the last step, Zabbix stops escalating but keeps the
  problem open. That is correct: keep paging forever and people mute the media type.
- **Acknowledgement stops escalation** by default. If acknowledgement should only stop
  the *page* and not the escalation, that is a separate operation flag, and it is worth
  thinking about rather than defaulting.

## Maintenance windows: the honest kind

| Need | Mechanism | Trap |
|---|---|---|
| planned patch window, one host | maintenance with **data collection** still on | turning collection off gives you a gap you will explain later |
| planned downtime, host is gone | maintenance **without** data collection | triggers suppressed; host shows "in maintenance", not "down" |
| recurring (every Sunday 02:00) | maintenance with a period | a one-off window that recurs is a cron with extra steps |
| stop one noisy trigger | **tag-based suppression** or raise the macro | do not disable the trigger; it will be forgotten |

Maintenance is per host/group **and tag-filtered** in 7.0, which is what lets
"suppress disk alerts on db-01 during the restore drill" be a rule instead of a click.

## Flap detection vs hysteresis

| Approach | Effect |
|---|---|
| hysteresis in the expression (`problem > 85`, `recovery < 80`) | fixes the cause; the trigger stops flapping |
| trigger "problem event generation mode: multiple" + flap detection (percent + sec) | suppresses the symptom after the fact |

Use both: hysteresis in the expression, flap detection as a backstop. Flap detection
needs a *percentage* that makes sense for the metric — 50% change on a CPU percentage
is noise, 50% on a disk-usage percentage is a real step.

## Alert hygiene, measured

| Metric | Target | Where |
|---|---|---|
| alerts per night | < 2 per on-call shift | Action log, filtered by time |
| % alerts actioned (ack in < 15 min) | > 90% | Action log "acknowledged by" |
| unsupported items | 0 | `../scripts/audit.sh` |
| triggers with no events in 90 days | review and delete | trigger list, last change |
| duplicate pages (same incident, two sources) | 0 | Alertmanager silences + this doc |

The last one is the reason for the single-router rule. A monitoring system that pages
twice for one incident is worse than one that pages once, because the second page is
the one that makes people stop reading.

# 02 — templates, items, triggers, discovery

Zabbix's power is that the data model is a **library**, not a config file: templates
are versioned objects, items have types, triggers are expressions over items, and
discovery creates items from a prototype. Once that clicks, most "Zabbix is hard"
complaints become "I was writing this by hand".

## The object model in one table

| Object | Is | Example |
|---|---|---|
| **host** | a monitored machine/device | `sw-core-01` |
| **interface** | how to reach it (agent IP, SNMP IP+port, JMX) | `10.40.0.1:161` SNMPv3 |
| **template** | a bundle of items/triggers/LLD/macros linked to hosts | `Template Net Huawei VRP by SNMP` |
| **item** | one measurement | `icmppingloss`, `system.cpu.util`, `vfs.fs.size[/,pused]` |
| **trigger** | a boolean expression over items | `avg(/host/vfs.fs.size[/,pused],5m)>85` |
| **discovery rule** | an LLD rule that produces item prototypes | filesystems, NICs, docker containers |
| **action** | "when trigger X fires → notify Y, escalate" | page on-call, then team lead at 15 min |
| **media type** | how a notification leaves Zabbix | webhook → Alertmanager, email, Telegram |
| **macro** | per-host or per-template variable | `{$DISK_WARN}=85` |

Everything above is API-addressable (`/api_jsonrpc.php`), which is why `../scripts/api-onboard.sh`
can create a host, link templates and set macros without clicking.

## Item types you will actually use

| Type | Use | Gotcha |
|---|---|---|
| Zabbix agent / agent (active) | OS-level metrics | active needs `Hostname=` to match the server exactly |
| SNMP agent | network gear | one OID per item; use LLD for interfaces |
| Dependent item | derive from one fetch (JSON → many items) | the *master* item's interval drives everything; dependent items add no polling |
| Trapper | push from a script/app | no schedule; if nothing pushes, the item is just old |
| HTTP agent | API checks, health endpoints | supports JSONPath, useful for "is my service healthy" |
| Calculated | arithmetic over other items | avoid for alerting: two items with different intervals make the result surprising |
| Script | run code on the server | a slow script blocks a poller; use the `zabbix-agent` type for cheap things |

**Dependent items are the single biggest efficiency win.** One HTTP agent item fetching
`/metrics` as JSON, plus 20 dependent items with JSONPath, is one request per interval
instead of 21. It also gives you one failure point that is easy to diagnose.

## Naming rules (the difference between a usable system and a wall of text)

```
item:     <subsystem>.<metric>[<instance>]        vfs.fs.size[/,pused]
          system.cpu.util[,user]                  net.if.in[eth0,bytes]
trigger:  <what> <condition> on <host>            "Disk / > 85% full"
template: Template <OS/vendor> <thing> by <tech>  Template Linux by Zabbix agent
macro:    {$UPPER_SNAKE} with a default in the template
```

Two rules that prevent 90% of the mess:

1. **Every threshold is a macro with a default in the template.** A literal
   `>85` in a trigger means editing triggers per host later, and nobody does it, so
   the number is wrong forever.
2. **Tags, not name prefixes.** `env:prod`, `role:db`, `site:colo` on the host let
   actions, dashboards and maintenance target groups without name-matching.

## Trigger expressions: the three that matter

```
# 1. threshold with sustained duration - never alert on a single sample
avg(/host/vfs.fs.size[/,pused],5m)>{$DISK_WARN:"dir"}

# 2. availability - "down" is not "one ping lost"
max(/host/icmpping,5m)=0

# 3. recovery must be clearly better than the alert, or you get flapping
#    problem: pused > 85   recovery: pused < 80   (hysteresis, not the same number)
```

The third is the one people skip, and it is why a busy host produces 200 emails.
Zabbix has flap detection (percent change + time window) as a backstop, but hysteresis
in the expression is the real fix.

## Low-level discovery: never write 40 interface items

| Discover | Keys | What comes out |
|---|---|---|
| interfaces | `net.if.discovery` | items per NIC, filtered by prototype |
| filesystems | `vfs.fs.discovery` | items per mount, excluding tmpfs/overlay via a filter |
| disks | `vfs.dev.discovery` | per-disk I/O |
| SNMP interfaces | `ifDescr` walk | per-port traffic/errors |
| docker containers | `docker.container_info` (plugin) | per-container state + CPU |

Two LLD traps:

- **Filters matter more than the rule.** A filesystem discovery without
  `{#FSTYPE} not in (tmpfs, overlay, squashfs)` creates items for things that will
  never fill and alerts nobody wants.
- **Item prototypes do not backfill.** A new prototype only produces values from the
  moment it is created; the "no data" gap is expected, not a bug.

## What a template must contain to be shippable

| Element | Why it is not optional |
|---|---|
| items with sensible intervals (60 s default) | 1 s intervals are how a 200-host deployment hits 1000 NVPS by accident |
| triggers with macro thresholds + hysteresis | otherwise every host needs hand-tuning |
| a "no data" trigger | a host that stops sending is the most common real incident; Zabbix does not alert on it by default |
| tags on hosts | actions/maintenance target tags, not host names |
| linked templates only downward | a template linked to a template is fine; a host linked to 12 templates is not |
| documentation in the template description | the field is `description`, and it is the only place the next person looks |

## Upgrading templates without breaking history

Template changes are configuration changes and are versioned by Zabbix itself
(*Administration → General → Housekeeping* keeps a config revision log). The safe loop:

```bash
# export the current template, edit in git, import back
./scripts/api-template.sh export "Template Net Huawei VRP by SNMP" > templates/huawei-vrp.yaml
$EDITOR templates/huawei-vrp.yaml
./scripts/api-template.sh import templates/huawei-vrp.yaml
```

Deleting an item that has history deletes the history and the trigger that used it.
Rename first (unlink + link under the new key), keep the old item for one retention
period, then delete. "I renamed an item and lost a year of graphs" is a classic.

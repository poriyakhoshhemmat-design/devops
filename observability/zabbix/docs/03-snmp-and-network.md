# 03 — SNMP and the network estate

This is the reason Zabbix is in this repository. Prometheus can poll SNMP, but it makes
you choose between writing an `snmp_exporter` generator file per vendor or hand-crafting
OIDs; Zabbix has 100+ device templates, per-interface LLD, and trap handling out of the
box. For 40 switches, that is the difference between a week and a quarter.

## SNMPv3, not v2c

v2c sends the community string in cleartext with every request — on a monitoring VLAN
that is *almost* fine, and "almost" is how a read-only credential becomes a write
credential after one misconfiguration. v3 gives authentication + privacy:

| Level | What it gives | Use when |
|---|---|---|
| `noAuthNoPriv` | nothing (same as v2c) | never, on anything you care about |
| `authNoPriv` | MD5/SHA authentication | legacy devices that cannot do better |
| `authPriv` | SHA auth + AES/DES encryption | **default** |

Zabbix interface fields map to the v3 parameters directly:

```
SNMP interface:  10.40.0.1 : 161
SNMP version:    3
Security level:  authPriv
Auth protocol:   SHA256        (SHA1 on older firmware)
Auth passphrase: {$SNMP_AUTH_PASS}    <- macro, per host or per template
Priv protocol:   AES256        (AES128/AES192 if the device lacks it)
Priv passphrase: {$SNMP_PRIV_PASS}
Context name:    (empty unless the vendor uses one, e.g. some Cisco IOS-XR)
Security name:   zbx_monitor
```

Create the SNMPv3 user on the device with a **read-only view** scoped to the MIBs you
poll. A monitoring user with `rw` is a second admin account that nobody rotates.

## Macros, not literals

| Macro | Scope | Why |
|---|---|---|
| `{$SNMP_AUTH_PASS}` | template (secret macro) | one place to rotate; secret macros are masked in the UI and API |
| `{$SNMP_PRIV_PASS}` | template (secret macro) | same |
| `{$IF_UTIL_WARN}` = 80 | template | threshold, overridable per switch model |
| `{$IF_ERR_WARN}` = 1% | template | error-rate trigger |
| `{$SNMP_TIMEOUT}` = 5 | template | slow WAN links need more than the default 4 s |

## What to monitor on every switch (and nothing more)

| Item | OID / template item | Why |
|---|---|---|
| ICMP | `icmpping`, `icmppingloss`, `icmppingsec` | up/down and latency, independent of SNMP |
| uptime | `sysUpTime` | proves a reboot (SNMP counters reset) |
| per-interface traffic & errors | `ifHCInOctets`, `ifHCOutOctets`, `ifInErrors`, `ifOutDiscards` | the actual capacity signal |
| interface state | `ifOperStatus` | a down port that should be up |
| CPU / memory | vendor OIDs (`cpmCPUTotal5minRev` on Cisco, `hwEntityCpuUsage` on Huawei) | vendor-specific; this is where templates earn their keep |
| power/fan/temperature | vendor OIDs | the hardware failure you only notice when it dies |
| SNMP reachability | `snmp.ping`-equivalent via a `get` of `sysDescr` | SNMP down but ICMP up = a credentials/ACL problem |

Deliberately **not** polled per interface: `ifXTable`-level byte counters every 30 s on
48 ports × 40 switches. That is 64k items and ~2000 NVPS for data you will look at once
a month. Poll traffic on uplinks at 60 s, and "all interfaces" at 5 min.

## Interface LLD: the filter is the design

```text
discovery rule:  ifDescr (SNMP walk)
  filter:        {#SNMPVALUE} not match "^(lo|Loopback|Null|Vlan1)$"
                 {#IFALIAS} not match "spare|unused"
  prototypes:    inbound bytes, outbound bytes, in errors, oper status
  overrides:     uplinks -> 60s interval, 95th-percentile trigger at {$UPLINK_WARN}
                 access ports -> 300s interval, errors-only triggers
```

Without the filter you create items for loopbacks and unused ports, and every
`ifOperStatus` flap on a spare port becomes a page.

## Traps vs polling

| | Polling | Traps |
|---|---|---|
| detects | trends, thresholds, slow degradation | events (link flap, OSPF neighbour down, PSU failure) |
| delivery | reliable, on a schedule | UDP, unordered, can be lost, needs `snmptrapd` |
| latency | one interval | near-instant |
| Zabbix | items + triggers | a `snmptrapd` writing `snmptraps.log`, server's SNMP trapper parsing it |

Use both. Traps for events (and for devices that only speak up when something
changes), polling for everything you need a graph of. Configure trap handling:

```bash
# on the server host (or the proxy that receives traps)
snmptrapd -On -Lf /var/lib/zabbix/snmptraps/snmptraps.log -p 162
# -> zabbix_server.conf: StartSNMPTrapper=1, SNMPTrapperFile=... (already set)
# -> then bind traps to triggers with an SNMP trap item (type: SNMP trap)
```

Trap handling has three failure points and no useful errors: the OID mapping, the
community/engine ID, and whether `snmptrapd` is actually running. Test with
`snmptrap -v2c -c public localhost '' 1.3.6.1.4.1.8072.2.3.0.1` and watch the file.

## Onboarding 40 devices without 40 manual hosts

Two rules: **discovery first**, API second.

1. **Network discovery rule** (one per subnet) with SNMP credentials, run daily.
   It finds the device and its interfaces; a discovery *action* can autoregister it
   into a group + template.
2. **Autoregistration for anything with an agent** (servers, not switches): the agent
   sends `HostMetadata`, the action matches `role:db`, the host lands in the right
   group with the right template. This is why `ZBX_HOSTMETADATA` is set in the compose.

For the rest (a vendor API, an IPAM export, a spreadsheet someone maintains), use
`../scripts/api-onboard.sh` — it is idempotent, so running it twice is not an incident.

```bash
./scripts/api-onboard.sh --host sw-core-01 --ip 10.40.0.1 --group "Network/Core" \
  --template "Net Huawei VRP by SNMP" --macro '{$SNMP_AUTH_PASS}=...' --tag site=colo
```

## When SNMP is the wrong tool

| Situation | Better |
|---|---|
| you need per-flow analysis | NetFlow/sFlow + a collector; SNMP gives you totals |
| the "device" is a Linux router | Zabbix agent + `net.if.*` items — richer and cheaper |
| you need sub-minute interface data | streaming telemetry (gNMI) on modern gear |
| the vendor MIB is unusable | a template is not worth a week; poll ICMP + SSH-scripted health check instead |

The honest measure of success here: adding the 41st switch takes 30 seconds and
produces a graph, an interface list, and an alert only when an uplink saturates.

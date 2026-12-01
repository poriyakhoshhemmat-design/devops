# Runbook: an agent stopped reporting

**Symptom.** The host turns red/grey, "no data" triggers fire, or the graph flatlines.
Zabbix shows one of: *ZBX_NOT_AVAILABLE* ("Get value from agent failed"), *unsupported
item*, or simply no new values.

The three states are different problems. Identify which one you have first:

| What the UI says | Meaning | Start at |
|---|---|---|
| **Agent not available** (host red) | the server could not connect at all | §1 connectivity |
| **Unsupported item** | it connected, the key/parameter is wrong | §3 items |
| **No data, host green** | values are not arriving (active mode) or the item is paused | §2 mode |

## §1 Connectivity (passive checks)

From the **Zabbix server container**, not your laptop:

```bash
docker compose exec server sh -c 'nc -z -w3 <AGENT_IP> 10050 && echo port-open || echo port-closed'
docker compose exec server sh -c 'zabbix_get -s <AGENT_IP> -p 10050 -k agent.ping'
```

| Result | Cause | Fix |
|---|---|---|
| `port-closed` | firewall or the agent is down | open 10050 from the server, `systemctl status zabbix-agent2` on the host |
| `port-open` but `zabbix_get` times out | agent's `Server=` allowlist does not include the server IP | add the server IP to `Server=` and restart the agent |
| `zabbix_get` returns `1` | connectivity is fine — the problem is the item (§3) | |
| `ZBX_TCP_READ_ERROR` | an ACL/firewall accepting then dropping | check the stateful firewall, not just the port |

The `Server=` allowlist is the single most common cause. It is also why the agent
refuses to answer your laptop: that is a feature, not a bug.

## §2 Active checks ("green host, no data")

Active agents connect out to 10051 — they never accept the server's connection.

```bash
# on the monitored host
grep -E '^(ServerActive|Hostname)=' /etc/zabbix/zabbix_agent2.conf
zabbix_agent2 -t system.uptime         # does the key work locally?
tail -50 /var/log/zabbix/zabbix_agent2.log | grep -iE 'cannot|failed|no active'
```

| Log line | Cause |
|---|---|
| `no active checks on server [server:10051]: host [app-01] not found` | the **Hostname** does not match a host name in Zabbix (case-sensitive, including the domain) |
| `cannot connect to [[server]:10051]: Connection refused` | the server's trapper is down or 10051 is not reachable |
| `failed to send data` repeatedly | network path; check whether a proxy is meant to be in front |
| nothing at all in the log | the agent is running with a different config file (`-c`) |

Fixing the Hostname: rename the host in the UI **or** fix the agent — do not do both at
once, or you will chase the mismatch twice.

## §3 Unsupported items

```bash
# list the unsupported items for one host via the API
curl -sS -H 'Content-Type: application/json-rpc' \
  -d '{"jsonrpc":"2.0","method":"item.get","params":{"output":["name","key_","error"],"filter":{"status":1},"host":"app-01"},"id":1,"auth":"'$AUTH'"}' \
  http://localhost:8080/api_jsonrpc.php | python3 -m json.tool
```

| `error` | Cause | Fix |
|---|---|---|
| `Unsupported item key` | typo or a key the agent plugin does not provide | `zabbix_get -k <key>` against the agent |
| `Timeout while executing a shell script` | UserParameter hangs | the script needs its own timeout: `timeout 5 ...` |
| `Cannot obtain filesystem information: [2] No such file` | LLD created an item for a mount that is gone | fix the LLD filter; the prototype keeps re-creating it |
| `Permission denied` | agent runs as `zabbix`, the file is `0600 root` | sudoers rule or a group read |
| `Value ... is not suitable for value type` | item type is Numeric but the key returns text | change the item's *Type of information* |

Unsupported items are **not** retried faster than their interval, so after fixing, use
*Now → Execute now* on the item rather than waiting.

## §4 The host is fine but Zabbix says otherwise

Check the *item's* last clock, not the host's:

```bash
# is the value fresh, or is the UI just cached?
curl -sS ... "item.get" params {"output":["lastclock","prevvalue","lastvalue"],"itemids":["<id>"]}
```

A green host with `lastclock` from yesterday is an active agent whose config changed —
`RefreshActiveChecks` (120 s default) means a silent change can take two minutes to
even be attempted.

## §5 Sustained: agent flapping

If the host oscillates between available and not, look for:

| Cause | Signal |
|---|---|
| `Timeout=4` too low for a loaded host | other items also time out at the same time of day |
| poller starvation | queue rises at the same moment; `make audit` |
| network path with packet loss | `icmppingloss` on the same host > 0 |
| agent restarting | agent log shows a new PID / "starting zabbix agent" |

Raise `Timeout` only after confirming it is not poller starvation — a bigger timeout
makes starvation worse.

## Closing the loop

```bash
./scripts/audit.sh          # unsupported items should be 0
# then in the UI: the host's "Latest data" for the item that was broken
```

Add a `nodata()` trigger to the template if the host had none: an agent that stops
sending is the most common real outage, and Zabbix does not alert on absence by
default.

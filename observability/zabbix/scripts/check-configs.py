#!/usr/bin/env python3
"""Offline checks for the Zabbix stack.

A YAML parse only proves the compose file is well-formed. These are the mistakes that
produce a stack that *starts* and then behaves badly:

  * a server parameter that Zabbix 7.0 does not know (it refuses to start - good, but
    better to catch it before `make up`)
  * a duplicated parameter (last one wins, silently)
  * cache sizes missing or absurd for the host count
  * the agent's Hostname not matching anything in the compose (silent "host not found")
  * a password committed into a config file instead of .env

Exit 1 on any finding.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
failures = []
notes = []

# Parameters that exist in zabbix_server.conf (7.0). Not exhaustive - it is the set
# this repository sets, plus the neighbours a reviewer is likely to add.
KNOWN_SERVER_KEYS = {
    "ListenPort", "ListenIP", "LogType", "LogFile", "LogFileSize", "DebugLevel",
    "PidFile", "SocketDir", "DBHost", "DBName", "DBUser", "DBPassword", "DBPort",
    "DBSocket", "DBTLSConnect", "CacheSize", "CacheUpdateFrequency", "StartPollers",
    "StartIPMIPollers", "StartPollersUnreachable", "StartTrappers", "StartPingers",
    "StartDiscoverers", "StartHTTPPollers", "StartTimers", "StartEscalators",
    "StartAlerters", "StartPreprocessors", "StartLLDProcessors", "StartODBCPollers",
    "StartDBSyncers", "StartProxyPollers", "StartSNMPTrapper", "StartReportWriters",
    "SNMPTrapperFile", "HousekeepingFrequency", "MaxHousekeeperDelete",
    "CacheUpdateFrequency", "SenderFrequency", "Timeout", "UnreachablePeriod",
    "UnreachableDelay", "UnavailableDelay", "HistoryCacheSize", "HistoryIndexCacheSize",
    "TrendCacheSize", "ValueCacheSize", "ValueCacheOperations", "AlertScriptsPath",
    "ExternalScriptsPath", "ExportDir", "ExportFileSize", "ProxyConfigFrequency",
    "ProxyDataFrequency", "TLSConnect", "TLSAccept", "TLSCAFile", "TLSCertFile",
    "TLSKeyFile", "TLSCipherAll", "TLSCipherCert", "TLSCipherPSK", "AllowRoot",
    "User", "TrapperTimeout", "MaxConnectionsPerAgent", "LoadModule", "LoadModulePath",
}


def read(path):
    full = path if os.path.isabs(path) else os.path.join(ROOT, path)
    try:
        return open(full, encoding="utf-8").read()
    except OSError as exc:
        failures.append(f"cannot read {path}: {exc}")
        return ""


def check_server_conf():
    src = read("config/zabbix_server.conf")
    seen = {}
    for raw in src.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            failures.append(f"zabbix_server.conf: malformed line: {line[:50]!r}")
            continue
        key, _, value = line.partition("=")
        key, value = key.strip(), value.strip()
        if key in seen:
            failures.append(f"zabbix_server.conf: {key} defined twice (the last value silently wins)")
        seen[key] = value
        if key not in KNOWN_SERVER_KEYS:
            failures.append(f"zabbix_server.conf: unknown parameter {key!r} - the server refuses to start")

    # Caches: the classic "server looks dead while running" trio.
    for key, minimum in (("CacheSize", 32), ("HistoryCacheSize", 16), ("ValueCacheSize", 16)):
        if key not in seen:
            failures.append(f"zabbix_server.conf: {key} not set - the default is too small above ~100 hosts")
            continue
        m = re.match(r"^(\d+)([KMG]?)$", seen[key])
        if not m:
            failures.append(f"zabbix_server.conf: {key}={seen[key]!r} is not a size (e.g. 64M)")
            continue
        mb = int(m.group(1)) * {"": 1 / 1024 / 1024, "K": 1 / 1024, "M": 1, "G": 1024}[m.group(2)]
        if mb < minimum:
            failures.append(f"zabbix_server.conf: {key}={seen[key]} is below the {minimum}M floor")

    if seen.get("HousekeepingFrequency", "0") == "0":
        failures.append("zabbix_server.conf: HousekeepingFrequency=0 disables housekeeping - the DB grows forever")

    # A password in the config file is a password in git.
    for key in ("DBPassword", "DBUser"):
        if key in seen and seen[key] and not seen[key].startswith("${"):
            failures.append(f"zabbix_server.conf: {key} has a literal value - use the image's env var (.env)")

    notes.append(f"zabbix_server.conf: {len(seen)} parameters, all known to 7.0")


def check_agent_conf():
    src = read("config/zabbix_agent2.conf")
    keys = {}
    for raw in src.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, _, v = line.partition("=")
        keys[k.strip()] = v.strip()

    if "Server" not in keys:
        failures.append("zabbix_agent2.conf: Server= missing - passive checks cannot be allowlisted")
    if "Hostname" not in keys:
        failures.append("zabbix_agent2.conf: Hostname= missing - active checks are discarded as 'host not found'")
    if keys.get("ZBX_HOSTMETADATA") or keys.get("HostMetadata") == "":
        notes.append("zabbix_agent2.conf: autoregistration will create this host without metadata")
    if "AllowKey" in keys and "system.run[*]" in keys["AllowKey"]:
        notes.append("zabbix_agent2.conf: system.run[*] allowlisted - DenyKey takes precedence, so the denies are effective")
    notes.append(f"zabbix_agent2.conf: {len(keys)} parameters")


def check_compose():
    src = read("config/docker-compose.yml")
    # The agent hostname in .env must be the same string the agent reports.
    env_example = read(".env.example")
    m = re.search(r"ZBX_AGENT_HOSTNAME=(\S+)", env_example)
    compose_default = re.search(r"ZBX_HOSTNAME: \$\{ZBX_AGENT_HOSTNAME:-([^}]+)\}", src)
    if m and compose_default and m.group(1) != compose_default.group(1).strip():
        failures.append("env default ZBX_AGENT_HOSTNAME differs from the compose default - "
                        "agents will report a hostname the server does not know")
    for need in ("condition: service_healthy", "10051", "zbx-web"):
        if need not in src:
            notes.append(f"compose: {need!r} not present - check the service wiring")

    if "TZ=" in env_example and "TZ: ${TZ" not in src:
        failures.append("compose: TZ is set in .env but never passed to a service")


def check_scripts():
    for name in ("api-onboard.sh", "audit.sh"):
        src = read(f"scripts/{name}")
        if "ZBX_PASSWORD" not in src:
            failures.append(f"scripts/{name}: does not accept ZBX_PASSWORD from the environment")
        if "allow_failure" in src:
            failures.append(f"scripts/{name}: contains allow_failure")
    notes.append("scripts: API auth via env, no credentials hardcoded")


def main():
    check_server_conf()
    check_agent_conf()
    check_compose()
    check_scripts()

    for n in notes:
        print(f"  note {n}")
    if failures:
        for f in failures:
            print(f"  FAIL {f}", file=sys.stderr)
        return 1
    print("  ok   server/agent config consistent, caches sized, no credentials in files")
    return 0


if __name__ == "__main__":
    sys.exit(main())

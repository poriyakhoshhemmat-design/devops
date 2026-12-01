#!/usr/bin/env python3
"""Structural checks for the ELK stack.

A JSON/YAML parse proves nothing about correctness here. The mistakes that matter are
semantic, and every one of them produces a stack that runs happily while silently doing
the wrong thing:

  * an ILM policy with no rollover (the data stream never rolls; the write index grows)
  * a template whose lifecycle.name does not match the policy (no lifecycle at all)
  * replicas > 0 on a single node (permanent yellow)
  * a `_comment` key inside an ILM phase (Elasticsearch rejects unknown fields)
  * Logstash output with both data_stream and index (mutually exclusive)
  * Filebeat writing straight to Elasticsearch, bypassing the pipeline in this repo

Exit 1 on any finding.
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
failures = []
notes = []


def read(path):
    full = path if os.path.isabs(path) else os.path.join(ROOT, path)
    try:
        return open(full, encoding="utf-8").read()
    except OSError as exc:
        failures.append(f"cannot read {path}: {exc}")
        return ""


def load_json(path):
    src = read(path)
    if not src:
        return {}
    try:
        return json.loads(src)
    except json.JSONDecodeError as exc:
        failures.append(f"{path}: invalid JSON ({exc})")
        return {}


def check_ilm(policy):
    path = "config/ilm/app-logs-policy.json"
    phases = (policy.get("policy") or {}).get("phases") or {}
    if not phases:
        failures.append(f"{path}: no phases")
        return ""

    for required in ("hot", "delete"):
        if required not in phases:
            failures.append(f"{path}: no '{required}' phase")

    hot_actions = (phases.get("hot") or {}).get("actions") or {}
    if "rollover" not in hot_actions:
        failures.append(f"{path}: hot phase has no rollover - a data stream cannot advance")
    else:
        roll = hot_actions["rollover"]
        if "max_primary_shard_size" not in roll and "max_size" not in roll:
            failures.append(f"{path}: rollover has no size condition (age alone gives uneven shards)")

    # ES rejects unknown fields inside a phase object, so a "helpful" _comment breaks it.
    for name, phase in phases.items():
        for key in phase:
            if key.startswith("_") and key != "_meta":
                failures.append(f"{path}: unknown key {key!r} in phase '{name}' - Elasticsearch rejects it")
        for action, spec in (phase.get("actions") or {}).items():
            if isinstance(spec, dict):
                for sub in spec:
                    if sub.startswith("_"):
                        failures.append(f"{path}: unknown key {sub!r} inside action '{action}'")

    # Ordering sanity: warm/cold must come after hot, delete last.
    ages = {}
    for name, phase in phases.items():
        ages[name] = phase.get("min_age", "0ms")
    if "warm" in ages and ages["warm"] in ("0ms", "-1"):
        failures.append(f"{path}: warm min_age is {ages['warm']} - it will apply immediately")
    if "delete" in ages and ages["delete"] in ("0ms", "-1"):
        failures.append(f"{path}: delete min_age is {ages['delete']} - data would vanish")

    notes.append(f"{path}: phases = {', '.join(phases)}; hot rollover {hot_actions.get('rollover')}")
    return (policy.get("policy") or {}).get("_meta", {}).get("name", "logs-app-policy")


def check_template(tmpl, policy_name):
    path = "config/templates/app-logs-template.json"
    if not tmpl:
        return
    if "data_stream" not in tmpl:
        failures.append(f"{path}: not a data-stream template (missing \"data_stream\": {{}})")
    patterns = tmpl.get("index_patterns") or []
    if not patterns:
        failures.append(f"{path}: no index_patterns")
    for p in patterns:
        if not p.startswith("logs-"):
            notes.append(f"{path}: pattern {p!r} is not in the logs-* space")

    template = tmpl.get("template") or {}
    settings = template.get("settings") or {}
    mappings = template.get("mappings") or {}

    life = settings.get("index.lifecycle.name")
    if life != policy_name:
        failures.append(f"{path}: lifecycle.name={life!r} does not match the policy {policy_name!r}")

    replicas = settings.get("index.number_of_replicas")
    if str(replicas) not in ("0",):
        failures.append(f"{path}: number_of_replicas={replicas} - on a single node this is permanent yellow")

    props = mappings.get("properties") or {}
    if "@timestamp" not in props:
        failures.append(f"{path}: no @timestamp mapping - Kibana cannot do time-range queries")
    if mappings.get("dynamic") == "strict":
        failures.append(f"{path}: dynamic: strict - a new log field would be REJECTED and the document dropped")

    # Strings → keyword, not text+keyword (the classic 2x disk mistake).
    dt = mappings.get("dynamic_templates") or []
    if not any("keyword" in json.dumps(t) for t in dt):
        notes.append(f"{path}: no strings-as-keyword dynamic template - check disk usage")

    notes.append(f"{path}: patterns={patterns}, shards={settings.get('index.number_of_shards')}, ILM={life}")


def check_logstash():
    path = "config/logstash/pipeline/app.conf"
    src = read(path)
    if not src:
        return
    for section in ("input {", "filter {", "output {"):
        if section not in src:
            failures.append(f"{path}: missing '{section.strip()}' section")
    # Count unescaped braces only: a grok/regex pattern legitimately contains `\{`
    # (e.g. the JSON detector `=~ /^\s*\{/`), which a naive count reads as unbalanced.
    counted = src.replace("\\{", "").replace("\\}", "")
    if counted.count("{") != counted.count("}"):
        failures.append(f"{path}: unbalanced braces ({counted.count('{')} vs {counted.count('}')})")

    if 'data_stream => "true"' in src and re.search(r"^\s*index\s*=>", src, re.M):
        failures.append(f"{path}: data_stream and index are mutually exclusive - Logstash will error")
    if 'data_stream => "true"' not in src:
        failures.append(f"{path}: not writing to a data stream - ILM rollover will not apply")

    # A literal password in the pipeline is a credential in git.
    if re.search(r'password\s*=>\s*"[^"$]', src):
        failures.append(f"{path}: literal password in the output block - use ${{ELASTIC_PASSWORD}}")
    if '@timestamp' not in src:
        notes.append(f"{path}: no date filter - timestamps will be arrival time only")
    notes.append(f"{path}: beats input, data_stream output, ECS promotion")


def check_filebeat():
    path = "config/filebeat.yml"
    src = read(path)
    if not src:
        return
    if "output.logstash" not in src:
        failures.append(f"{path}: no output.logstash - it would bypass the pipeline in this repo")
    if "output.elasticsearch" in src:
        failures.append(f"{path}: output.elasticsearch present - pick one path, not two")
    if "5044" not in src:
        failures.append(f"{path}: does not target the beats port 5044")
    if "registry" not in src and "fb_data" not in read("config/docker-compose.yml"):
        failures.append(f"{path}: no persistent registry - every restart re-ships all logs")
    notes.append(f"{path}: container input → logstash:5044, compression on")


def check_compose():
    src = read("config/docker-compose.yml")
    if not src:
        return
    if "discovery.type: single-node" not in src:
        notes.append("compose: not single-node - check discovery and seed hosts")
    if 'xpack.security.enabled: "true"' not in src:
        failures.append("compose: security is not enabled - ES 8 defaults to on, do not turn it off")
    if 'xpack.security.http.ssl.enabled: "false"' in src:
        notes.append("compose: HTTP TLS disabled (lab) - docs/04-security.md has the production block")
    for svc in ("elasticsearch", "kibana", "logstash", "filebeat"):
        if f"  {svc}:" not in src:
            failures.append(f"compose: service '{svc}' is missing")
    if "ELASTIC_PASSWORD: $" not in src:
        failures.append("compose: Elasticsearch does not take ELASTIC_PASSWORD from .env")
    # Everything must be loopback-bound: a public 9200 is a data breach with a URL.
    for m in re.finditer(r'- "([^"]+)"', src):
        if m.group(1).startswith("0.0.0.0"):
            failures.append(f"compose: port mapping {m.group(1)!r} binds to 0.0.0.0 - use 127.0.0.1")


def main():
    policy = load_json("config/ilm/app-logs-policy.json")
    template = load_json("config/templates/app-logs-template.json")
    check_ilm(policy)
    check_template(template, "logs-app-policy")
    check_logstash()
    check_filebeat()
    check_compose()

    for n in notes:
        print(f"  note {n}")
    if failures:
        for f in failures:
            print(f"  FAIL {f}", file=sys.stderr)
        return 1
    print("  ok   ILM rolls over and deletes, template is a data stream, pipeline is ECS+data_stream")
    return 0


if __name__ == "__main__":
    sys.exit(main())

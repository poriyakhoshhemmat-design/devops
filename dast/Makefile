SHELL := /bin/bash
SHELLCHECK ?= shellcheck
PYTHON ?= python3

.PHONY: help validate validate-shell validate-scope validate-plan scope-tests baseline api full

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

validate: validate-shell validate-scope validate-plan scope-tests ## all offline checks
	@$(PYTHON) scripts/check-dast-configs.py
	@echo "dast: all offline checks passed (no target was scanned)"

validate-shell: ## shellcheck + bash -n
	@$(SHELLCHECK) --severity=warning owasp-zap/scripts/*.sh && echo "  shellcheck: ok"
	@for f in owasp-zap/scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"

validate-scope: ## every scope file parses, has an owner and an expiry
	@for f in scope/*.yaml; do \
		$(PYTHON) -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])) or {}; \
assert d.get('authorized_by'), 'no authorized_by'; \
assert d.get('authorized_until'), 'no authorized_until - authorisation must expire'; \
assert d.get('targets'), 'no targets'" "$$f" || exit 1; \
		printf '  %-22s ok\n' "$$f"; done

validate-plan: ## the automation plan has the jobs an authenticated scan needs
	@$(PYTHON) -c "import yaml; \
p=yaml.safe_load(open('owasp-zap/config/zap-automation.yaml')); \
jobs=[j['type'] for j in p['jobs']]; \
req=['spider','activeScan','passiveScan-wait','report']; \
missing=[j for j in req if j not in jobs]; \
assert not missing, 'plan is missing jobs: %s' % missing; \
ctx=p['env']['contexts'][0]; \
assert ctx.get('authentication',{}).get('verification'), 'no auth verification - a logged-out scan is silent'; \
assert ctx.get('authentication',{}).get('verification',{}).get('loggedInRegex'), 'no loggedInRegex'; \
print('  plan jobs:', ', '.join(jobs))" || exit 1
	@$(PYTHON) -c "import sys; \
rows=[l.split('\t') for l in open('owasp-zap/config/zap-rules.tsv') if l.strip() and not l.startswith('#')]; \
bad=[r for r in rows if len(r) < 2 or r[1].strip() not in ('FAIL','WARN','IGNORE','INFO')]; \
assert not bad, 'bad rules rows: %s' % bad[:3]; \
print('  rules.tsv: %d rule(s), %d FAIL' % (len(rows), sum(1 for r in rows if r[1].strip()=='FAIL')))" || exit 1

# ---------------------------------------------------------------------------
# Demonstrations that need no target. These are the behaviours that matter:
# the authorisation gate is the difference between a scanner and an attack tool.
# ---------------------------------------------------------------------------
scope-tests: ## prove the authorisation gate: 1 pass, 3 refusals (no traffic sent)
	@set -e; \
	./owasp-zap/scripts/zap-scan.sh --mode baseline --target http://localhost:8080 \
		--scope scope/local.yaml --check-only >/dev/null \
		&& echo "  ok   in-scope passive scan authorised"; \
	if ./owasp-zap/scripts/zap-scan.sh --mode baseline --target https://evil.example.com \
		--scope scope/local.yaml --check-only >/dev/null 2>&1; then \
		echo "  FAIL out-of-scope target was authorised"; exit 1; \
	else echo "  ok   out-of-scope target refused"; fi; \
	printf 'environment: prod\nauthorized_by: poriya\nauthorized_until: 2027-12-31\ntargets:\n  - https://app.example.com\nactive_scanning: false\n' > /tmp/scope-passive-only.yaml; \
	if ./owasp-zap/scripts/zap-scan.sh --mode full --target https://app.example.com \
		--scope /tmp/scope-passive-only.yaml --check-only >/dev/null 2>&1; then \
		echo "  FAIL active scan allowed where active_scanning is false"; exit 1; \
	else echo "  ok   active scan refused on a passive-only scope"; fi; \
	if ./owasp-zap/scripts/zap-scan.sh --mode baseline --target http://localhost:8080 \
		--scope scope/missing.yaml --check-only >/dev/null 2>&1; then \
		echo "  FAIL missing scope file was accepted"; exit 1; \
	else echo "  ok   missing scope file refused"; fi

baseline: ## passive scan against the local stack (TARGET=...)
	@owasp-zap/scripts/zap-scan.sh --mode baseline --target "$${TARGET:-http://localhost:8080}" --scope scope/local.yaml

api: ## OpenAPI-driven scan (TARGET=..., SPEC=openapi.json)
	@owasp-zap/scripts/zap-scan.sh --mode api --target "$${TARGET:-http://localhost:8080}" \
		--spec "$${SPEC:-openapi.json}" --scope scope/local.yaml

full: ## active scan against staging (needs active_scanning: true in the scope)
	@owasp-zap/scripts/zap-scan.sh --mode full --target "$${TARGET:-https://staging.example.com}" --scope scope/staging.yaml

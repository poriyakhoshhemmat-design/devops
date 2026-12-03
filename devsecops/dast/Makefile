SHELL := /bin/bash
SHELLCHECK ?= shellcheck
PYTHON ?= python3

.PHONY: help scope-tests baseline api full

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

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

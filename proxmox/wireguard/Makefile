SHELL := /bin/bash

.PHONY: help validate audit status keys endpoints

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-12s\033[0m %s\n", $$1, $$2}'

validate: ## shellcheck + bash -n + static config audit (no tunnel needed)
	@shellcheck --severity=warning scripts/*.sh && echo "shellcheck: ok"
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "bash syntax: ok"
	@./scripts/wg-audit.sh

status: ## per-peer handshake age, throughput and verdict
	@./scripts/wg-status.sh

audit: ## static audit of the sample configs only
	@./scripts/wg-audit.sh

keys: ## generate a keypair: make keys NAME=laptop-poriya
	@test -n "$(NAME)" || { echo "usage: make keys NAME=<peer-name>"; exit 2; }
	@./scripts/wg-keygen.sh "$(NAME)"

endpoints: ## what the two site configs point at
	@grep -H -E '^[[:space:]]*(Address|Endpoint|AllowedIPs|MTU|PersistentKeepalive)' configs/site-*.conf

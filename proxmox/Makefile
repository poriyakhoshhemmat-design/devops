SHELL := /bin/bash
OPS := preflight.sh

.PHONY: help validate audit audit-remote nodes config-check

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-16s\033[0m %s\n", $$1, $$2}'

validate: ## docs/config/script checks that need no cluster
	@echo "== shellcheck =="
	@shellcheck --severity=warning scripts/*.sh storage/scripts/*.sh storage/config/*.sh && echo "  ok"
	@echo "== bash syntax =="
	@for f in scripts/*.sh storage/scripts/*.sh storage/config/*.sh; do bash -n "$$f" || exit 1; done && echo "  ok"
	@echo "== config sanity =="
	@./scripts/check-configs.sh

audit: ## read-only cluster health report
	@./scripts/cluster-audit.sh

audit-remote: ## cluster report including the second site over WireGuard
	@./scripts/cluster-audit.sh --remote

nodes: ## list cluster members as corosync sees them
	@corosync-quorumtool -l

config-check: ## compare this repo's configs with the live node (diff only)
	@for f in config/network/interfaces config/corosync.conf config/ha/resources.cfg; do \
		echo "== $$f"; diff -u "$$f" "/etc/pve/$$(basename $$f)" 2>/dev/null || \
		diff -u "$$f" "/etc/network/$$(basename $$f)" 2>/dev/null || echo "  (not comparable on this host)"; \
	done

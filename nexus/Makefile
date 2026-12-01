SHELL := /bin/bash
NEXUS_URL ?= https://nexus.lab.internal:8443

.PHONY: help validate audit verify-cache bootstrap bootstrap-apply status

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

validate: ## script + config checks that need no server
	@shellcheck --severity=warning scripts/*.sh && echo "  shellcheck: ok"
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"
	@python3 scripts/check-groovy.py config/repos.groovy
	@echo "  config files:" && ls config/ | sed 's/^/    /'

audit: ## read-only health report (needs NEXUS_ADMIN_PASSWORD)
	@NEXUS_URL=$(NEXUS_URL) ./scripts/nexus-audit.sh

verify-cache: ## prove caching: make verify-cache FMT=npm PKG=lodash VER=4.17.21
	@test -n "$(FMT)" -a -n "$(PKG)" || { echo "usage: make verify-cache FMT=npm PKG=lodash VER=4.17.21"; exit 2; }
	@NEXUS_URL=$(NEXUS_URL) ./scripts/nexus-verify-cache.sh --format "$(FMT)" \
		--package "$(PKG)" $(if $(VER),--version "$(VER)",) $(if $(PATH),--path "$(PATH)",)

status: ## instance status
	@curl -sf $(NEXUS_URL)/service/rest/v1/status >/dev/null && echo "api: up" || echo "api: down"

bootstrap: ## dry-run the repository/role provisioning
	@NEXUS_URL=$(NEXUS_URL) ./scripts/nexus-bootstrap.sh --dry-run

bootstrap-apply: ## apply the provisioning (needs NEXUS_ADMIN_PASSWORD)
	@NEXUS_URL=$(NEXUS_URL) ./scripts/nexus-bootstrap.sh --apply

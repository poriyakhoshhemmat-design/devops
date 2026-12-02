SHELL := /bin/bash
ALIAS ?= silo-a
MC ?= mc

.PHONY: help validate audit verify bootstrap bootstrap-apply status

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

validate: ## script + config checks that need no cluster
	@shellcheck --severity=warning scripts/*.sh && echo "shellcheck: ok"
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "bash syntax: ok"
	@for f in config/policies/*.json config/ilm/*.json; do python3 -m json.tool "$$f" >/dev/null || exit 1; done && echo "json: ok"
	@python3 -c "import yaml,sys; list(yaml.safe_load_all(open('config/kes-config.yaml')))" && echo "kes yaml: ok"

audit: ## read-only health report (capacity, drives, heal, replication, public buckets)
	@ALIAS=$(ALIAS) ./scripts/silo-audit.sh

status: ## cluster summary in one screen
	@$(MC) admin info $(ALIAS) 2>/dev/null | head -25 || echo "SKIP: mc or alias $(ALIAS) unavailable"

verify: ## sample objects and compare both sites (make verify BUCKET=pg-backups)
	@test -n "$(BUCKET)" || { echo "usage: make verify BUCKET=<bucket> [SAMPLES=50] [PREFIX=]"; exit 2; }
	@./scripts/silo-verify-replication.sh --bucket "$(BUCKET)" \
		--samples "$(or $(SAMPLES),25)" $(if $(PREFIX),--prefix "$(PREFIX)",)

bootstrap: ## dry-run the bucket/user/policy/ILM setup
	@./scripts/silo-bootstrap.sh --dry-run

bootstrap-apply: ## apply the bucket/user/policy/ILM setup (asks for nothing, be sure)
	@./scripts/silo-bootstrap.sh --apply

replicate: ## join site B to the replication group (dry-run unless APPLY=1)
	@./scripts/silo-bootstrap.sh $(if $(APPLY),--apply,--dry-run) --site-b

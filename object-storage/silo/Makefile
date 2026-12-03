SHELL := /bin/bash
ALIAS ?= silo-a
MC ?= mc

.PHONY: help audit verify bootstrap bootstrap-apply status

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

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

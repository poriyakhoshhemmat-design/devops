SHELL := /bin/bash
COMPOSE := docker compose --env-file .env -f config/docker-compose.yml
SHELLCHECK ?= shellcheck
PYTHON ?= python3

.PHONY: help validate up down restart status health bootstrap snapshot snapshot-list security shell clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

validate: ## compose model + ILM/template/pipeline structure + scripts
	@test -f .env || (cp .env.example .env && echo "created .env - set ELASTIC_PASSWORD and KIBANA_PASSWORD")
	$(COMPOSE) config -q && echo "  compose: ok"
	@$(PYTHON) scripts/check-configs.py
	@$(SHELLCHECK) --severity=warning scripts/*.sh && echo "  shellcheck: ok"
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"
	@echo "elk: all offline checks passed (no container was started)"

up: ## start elasticsearch + kibana + logstash + filebeat
	@test -f .env || (cp .env.example .env && echo "created .env - set the passwords")
	$(COMPOSE) up -d
	@echo "elasticsearch needs ~90s. then: make security && make status"

down: ## stop the stack, keep the data volumes
	$(COMPOSE) down

restart: ## restart one service (SVC=elasticsearch|kibana|logstash|filebeat)
	$(COMPOSE) restart $(or $(SVC),elasticsearch)

status: ## cluster health, watermark, indexing pressure, ILM state
	@./scripts/health.sh --full

health: ## quick health (no shard detail)
	@./scripts/health.sh

security: ## apply ILM + template + service accounts (idempotent)
	@./scripts/bootstrap.sh

bootstrap: security ## alias for security

snapshot: ## register the repository and take a snapshot, verified
	@./scripts/snapshot.sh

snapshot-list: ## list snapshots in the repository
	@./scripts/snapshot.sh --list

shell: ## curl the cluster as elastic (E='/_cat/indices?v')
	@curl -sS -u elastic:$${ELASTIC_PASSWORD} "http://localhost:$${ES_PORT:-9200}$${E:-/_cluster/health?pretty}" | $(PYTHON) -m json.tool 2>/dev/null || true

clean: ## remove the stack AND all data volumes (DESTRUCTIVE)
	@printf 'this deletes every index and snapshot. type "yes": '; read -r a; [ "$$a" = yes ] || exit 1
	$(COMPOSE) down -v

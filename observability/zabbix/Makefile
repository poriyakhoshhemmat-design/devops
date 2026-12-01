SHELL := /bin/bash
COMPOSE := docker compose --env-file .env -f config/docker-compose.yml
SHELLCHECK ?= shellcheck
PYTHON ?= python3

.PHONY: help validate up down restart status logs audit onboard shell clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

validate: ## compose model + conf syntax + scripts, without starting anything
	@test -f .env || (cp .env.example .env && echo "created .env - set POSTGRES_PASSWORD")
	$(COMPOSE) config -q && echo "  compose: ok"
	@$(PYTHON) scripts/check-configs.py
	@$(SHELLCHECK) --severity=warning scripts/*.sh && echo "  shellcheck: ok"
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"
	@echo "zabbix: all offline checks passed (no container was started)"

up: ## start postgres + server + web + agent
	@test -f .env || (cp .env.example .env && echo "created .env - set POSTGRES_PASSWORD")
	$(COMPOSE) up -d
	@echo "web: http://localhost:$${ZBX_WEB_PORT:-8080}  (Admin / zabbix - change it now)"
	@echo "wait ~60s for the frontend; then: make status"

down: ## stop the stack, keep the DB volume
	$(COMPOSE) down

restart: ## restart the server only (config reload)
	$(COMPOSE) restart server

status: ## container health + audit (read-only)
	@$(COMPOSE) ps
	@./scripts/audit.sh

logs: ## tail the server log
	$(COMPOSE) logs -f --tail=100 server

audit: ## read-only health audit, including DB sizes
	@./scripts/audit.sh --db

onboard: ## create/update a host (HOST=... IP=... GROUP=... TEMPLATE=...)
	@test -n "$(HOST)" -a -n "$(IP)" || { echo "usage: make onboard HOST=sw-01 IP=10.40.0.1 GROUP=Network/Core TEMPLATE='Net Huawei VRP by SNMP' IFACE=snmp"; exit 2; }
	./scripts/api-onboard.sh --host "$(HOST)" --ip "$(IP)" \
		--group "$(or $(GROUP),Linux/Servers)" \
		--template "$(or $(TEMPLATE),Linux by Zabbix agent)" \
		--interface "$(or $(IFACE),agent)"

shell: ## psql into the history database
	$(COMPOSE) exec db psql -U $${POSTGRES_USER:-zabbix} -d $${POSTGRES_DB:-zabbix}

clean: ## remove the stack AND the database volume (DESTRUCTIVE)
	$(COMPOSE) down -v

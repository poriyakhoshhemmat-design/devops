SHELL := /bin/bash
COMPOSE := docker compose
# promtool from the same version as the prometheus image
PROMTOOL ?= promtool

.PHONY: help up down restart logs ps config validate reload alerts test-alert backup clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-14s\033[0m %s\n", $$1, $$2}'

up: config ## start the stack
	$(COMPOSE) up -d
	@echo
	@echo "Prometheus  http://localhost:9090"
	@echo "Alertmanager http://localhost:9093"
	@echo "Grafana     http://localhost:3000 (admin / see .env)"

down: ## stop the stack (keeps volumes)
	$(COMPOSE) down

clean: ## stop and delete volumes - destroys history
	$(COMPOSE) down -v

restart: ## recreate containers
	$(COMPOSE) up -d --force-recreate

logs: ## tail logs (make logs S=prometheus)
	$(COMPOSE) logs -f --tail=100 $(S)

ps: ## container status
	$(COMPOSE) ps

config: .env alertmanager/alertmanager.yml ## render alertmanager config from .env
	@echo "config rendered"

.env:
	cp .env.example .env
	@echo "created .env - set GF_ADMIN_PASSWORD and webhook URLs"

alertmanager/alertmanager.yml: alertmanager/alertmanager.example.yml .env scripts/gen-alertmanager.sh
	./scripts/gen-alertmanager.sh

validate: ## static checks: compose model, prometheus config, rules, dashboards
	$(COMPOSE) config -q && echo "compose: ok"
	$(PROMTOOL) check config --syntax-only prometheus/prometheus.yml
	$(PROMTOOL) check rules prometheus/rules/
	@for f in grafana/dashboards/*.json; do python3 -m json.tool "$$f" >/dev/null && echo "json: $$f ok"; done

reload: ## hot-reload prometheus config and rules
	curl -sS -X POST http://localhost:9090/-/reload && echo "prometheus reloaded"

alerts: ## show currently firing alerts
	@curl -s http://localhost:9093/api/v2/alerts | python3 -m json.tool

test-alert: ## send a test alert through alertmanager
	@curl -sS -X POST -H 'Content-Type: application/json' http://localhost:9093/api/v2/alerts -d '[{"labels":{"alertname":"TestAlert","severity":"critical","instance":"manual"},"annotations":{"summary":"manual test alert","description":"sent by make test-alert"}}]' && echo "sent"

backup: ## snapshot prometheus TSDB to ./backups
	@mkdir -p backups && curl -sS -X POST http://localhost:9090/api/v1/admin/tsdb/snapshot && echo "snapshot created inside the container, copy from /prometheus/snapshots"

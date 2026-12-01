SHELL := /bin/bash
# --env-file: compose looks for .env next to the compose file, not at the repo root.
COMPOSE_PG := docker compose --env-file .env -f postgres/docker-compose.yml
COMPOSE_GALERA := docker compose --env-file .env -f mariadb/docker-compose.yml
PROMTOOL ?= promtool

.PHONY: help validate pg-up pg-down pg-status pg-logs pg-pool pg-failover-drill pg-restore-drill \
        galera-up galera-down galera-status galera-logs galera-proxy galera-restore-drill alerts-check clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-22s\033[0m %s\n", $$1, $$2}'

validate: ## compose model + Prometheus rules + shellcheck
	@test -f .env || (cp .env.example .env && echo "created .env from .env.example")
	@test -f mariadb/galera-secrets.cnf || cp mariadb/galera-secrets.example.cnf mariadb/galera-secrets.cnf
	$(COMPOSE_PG) config -q && echo "postgres compose: ok"
	$(COMPOSE_GALERA) config -q && echo "galera compose: ok"
	$(COMPOSE_GALERA) --profile proxy config -q && echo "galera compose (proxy): ok"
	$(PROMTOOL) check rules postgres/alerts.yml mariadb/alerts.yml
	@if command -v shellcheck >/dev/null; then shellcheck postgres/scripts/*.sh postgres/init/*.sh mariadb/scripts/*.sh && echo "shellcheck: ok"; fi

# ---------------- PostgreSQL ----------------
pg-up: ## start primary + replica (creates .env if missing)
	@test -f .env || (cp .env.example .env && echo "created .env - change the passwords")
	$(COMPOSE_PG) up -d
	@echo "primary :5432   replica :5433   (read-only)"

pg-down: ## stop and remove containers, keep data
	$(COMPOSE_PG) down

pg-pool: ## show the PgBouncer config and how to run it (not a compose service)
	@echo "PgBouncer is intentionally not a container: it belongs next to the app."
	@echo "  pg_config:  postgres/pgbouncer.ini"
	@echo "  run:        docker run --rm -p 6432:6432 -v \$$PWD/postgres/pgbouncer.ini:/etc/pgbouncer/pgbouncer.ini:ro edoburu/pgbouncer"
	@echo "  verify:     psql -h 127.0.0.1 -p 6432 -U app -d appdb -c 'show pools;'"

pg-status: ## replication state, lag, slots
	./postgres/scripts/check_replication.sh

pg-logs: ## tail postgres logs
	$(COMPOSE_PG) logs -f --tail=100 pg-primary pg-replica

pg-failover-drill: ## dry-run the failover; use `make pg-failover-drill APPLY=1` to run it
	./postgres/scripts/failover_drill.sh $(if $(APPLY),--apply,)

pg-restore-drill: ## logical restore drill (dry-run unless APPLY=1)
	./postgres/scripts/restore_drill.sh $(if $(APPLY),--apply,)

# ---------------- MariaDB / Galera ----------------
galera-up: ## bootstrap node 0, then join nodes 1 and 2
	@test -f .env || (cp .env.example .env && echo "created .env - change the passwords")
	$(COMPOSE_GALERA) up -d mariadb-0
	@printf 'waiting for mariadb-0 to become healthy...\n'
	@until [ "$$(docker inspect -f '{{.State.Health.Status}}' mariadb-0 2>/dev/null)" = "healthy" ]; do sleep 3; done
	$(COMPOSE_GALERA) up -d mariadb-1 mariadb-2
	@echo "cluster: mariadb-0..2 on :3306 (node 0 publishes the port)"

galera-proxy: ## add MaxScale (read-write split on :4006, reads on :4008)
	$(COMPOSE_GALERA) --profile proxy up -d maxscale

galera-down: ## stop the cluster, keep data
	$(COMPOSE_GALERA) down

galera-status: ## wsrep membership, queue, flow control
	./mariadb/scripts/check_galera.sh

galera-logs: ## tail galera logs
	$(COMPOSE_GALERA) logs -f --tail=100 mariadb-0 mariadb-1 mariadb-2

galera-restore-drill: ## logical dump + restore drill (dry-run unless APPLY=1)
	./mariadb/scripts/restore_drill.sh $(if $(APPLY),--apply,)

alerts-check: ## validate the Prometheus rules only
	$(PROMTOOL) check rules postgres/alerts.yml mariadb/alerts.yml

clean: ## stop everything and delete all data volumes
	$(COMPOSE_PG) down -v
	$(COMPOSE_GALERA) down -v
	rm -rf backups

SHELL := /bin/bash
# --env-file: compose looks for .env next to the compose file, not at the repo root.
COMPOSE_PG := docker compose --env-file .env -f cluster/postgres/docker-compose.yml
COMPOSE_GALERA := docker compose --env-file .env -f cluster/mariadb/docker-compose.yml
SINGLE := postgresql mysql mariadb mssql redis mongodb
CLUSTER := postgres mariadb redis mongodb
PROMTOOL ?= promtool
SHELLCHECK ?= shellcheck

.PHONY: help validate validate-compose validate-rules validate-shell \
        pg-up pg-down pg-status pg-logs pg-pool pg-failover-drill pg-restore-drill \
        galera-up galera-down galera-status galera-logs galera-proxy galera-restore-drill \
        single-up single-down single-ps single-backup alerts-check clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-22s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------------------
# Validation: all eight stacks (4 single-node + 2 cluster + 1 profile), the 21
# alert rules, and every script. Nothing is started.
# ---------------------------------------------------------------------------
validate: validate-compose validate-rules validate-shell ## everything offline
	@echo "databases: all offline checks passed"

validate-compose: ## compose model for every stack
	@test -f .env || (cp .env.example .env && echo "created .env from .env.example")
	@test -f cluster/mariadb/galera-secrets.cnf || cp cluster/mariadb/galera-secrets.example.cnf cluster/mariadb/galera-secrets.cnf
	$(COMPOSE_PG) config -q && echo "  cluster/postgres: ok"
	$(COMPOSE_GALERA) config -q && echo "  cluster/mariadb: ok"
	$(COMPOSE_GALERA) --profile proxy config -q && echo "  cluster/mariadb (proxy profile): ok"
	@for db in $(SINGLE); do \
		(cd single-node/$$db && test -f .env || cp .env.example .env; \
		 docker compose config -q && echo "  single-node/$$db: ok") || exit 1; done
	@for db in redis mongodb; do \
		(cd cluster/$$db && test -f .env || cp .env.example .env; \
		 docker compose config -q && echo "  cluster/$$db: ok") || exit 1; done

validate-rules: ## Prometheus rules used by the cluster stacks
	$(PROMTOOL) check rules cluster/postgres/alerts.yml cluster/mariadb/alerts.yml

validate-shell: ## shellcheck + bash -n on every script
	$(SHELLCHECK) --severity=warning cluster/postgres/scripts/*.sh cluster/postgres/init/*.sh \
		cluster/mariadb/scripts/*.sh cluster/redis/scripts/*.sh cluster/redis/config/entrypoint.sh \
		cluster/mongodb/scripts/*.sh single-node/*/scripts/*.sh && echo "  shellcheck: ok"
	@for f in cluster/postgres/scripts/*.sh cluster/mariadb/scripts/*.sh single-node/*/scripts/*.sh; do \
		bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"

# ---------------------------------------------------------------------------
# Single-node stacks: one command for the one you want.
# ---------------------------------------------------------------------------
single-up: ## start a single-node stack (DB=postgresql|mysql|mariadb|mssql)
	@test -n "$(DB)" || { echo "usage: make single-up DB=postgresql"; exit 2; }
	@cd single-node/$(DB) && test -f .env || (cp .env.example .env && echo "created .env - set the password")
	cd single-node/$(DB) && docker compose up -d
	@echo "see single-node/$(DB)/README.md for the port and the verify query"

single-down: ## stop a single-node stack, keep the volume (DB=...)
	@test -n "$(DB)" || { echo "usage: make single-down DB=mysql"; exit 2; }
	cd single-node/$(DB) && docker compose down

single-ps: ## health of every single-node stack that is running
	@for db in $(SINGLE); do printf '%-12s ' "$$db"; \
		(cd single-node/$$db && docker compose ps --format '{{.Status}}' 2>/dev/null | head -1 || true); done

single-backup: ## logical backup of a single-node stack (DB=...)
	@test -n "$(DB)" || { echo "usage: make single-backup DB=postgresql"; exit 2; }
	cd single-node/$(DB) && ./scripts/backup.sh

# ---------------- PostgreSQL cluster ----------------
pg-up: ## start primary + replica (creates .env if missing)
	@test -f .env || (cp .env.example .env && echo "created .env - change the passwords")
	$(COMPOSE_PG) up -d
	@echo "primary :5432   replica :5433   (read-only)"

pg-down: ## stop and remove containers, keep data
	$(COMPOSE_PG) down

pg-pool: ## show the PgBouncer config and how to run it (not a compose service)
	@echo "PgBouncer is intentionally not a container: it belongs next to the app."
	@echo "  config:  cluster/postgres/pgbouncer.ini"
	@echo "  run:     docker run --rm -p 6432:6432 -v \$$PWD/cluster/postgres/pgbouncer.ini:/etc/pgbouncer/pgbouncer.ini:ro edoburu/pgbouncer"
	@echo "  verify:  psql -h 127.0.0.1 -p 6432 -U app -d appdb -c 'show pools;'"

pg-status: ## replication state, lag, slots
	./cluster/postgres/scripts/check_replication.sh

pg-logs: ## tail postgres logs
	$(COMPOSE_PG) logs -f --tail=100 pg-primary pg-replica

pg-failover-drill: ## dry-run the failover; use `make pg-failover-drill APPLY=1` to run it
	./cluster/postgres/scripts/failover_drill.sh $(if $(APPLY),--apply,)

pg-restore-drill: ## logical restore drill (dry-run unless APPLY=1)
	./cluster/postgres/scripts/restore_drill.sh $(if $(APPLY),--apply,)

# ---------------- MariaDB / Galera cluster ----------------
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
	./cluster/mariadb/scripts/check_galera.sh

galera-logs: ## tail galera logs
	$(COMPOSE_GALERA) logs -f --tail=100 mariadb-0 mariadb-1 mariadb-2

galera-restore-drill: ## logical dump + restore drill (dry-run unless APPLY=1)
	./cluster/mariadb/scripts/restore_drill.sh $(if $(APPLY),--apply,)

alerts-check: ## validate the Prometheus rules only
	$(PROMTOOL) check rules cluster/postgres/alerts.yml cluster/mariadb/alerts.yml

clean: ## stop everything and delete all data volumes (DESTRUCTIVE)
	$(COMPOSE_PG) down -v
	$(COMPOSE_GALERA) down -v
	@for db in $(SINGLE); do (cd single-node/$$db && docker compose down -v); done
	rm -rf backups single-node/*/backups

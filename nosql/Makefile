# nosql — validation and operations
#
# Nothing here is started by `validate`: it checks the compose model and the scripts, which is
# what can run without pulling multi-hundred-megabyte images.
SHELL := /bin/bash
SINGLE := redis mongodb
CLUSTER := redis mongodb
SHELLCHECK ?= shellcheck

.PHONY: help up down status logs clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-22s\033[0m %s\n", $$1, $$2}'

up: ## start every stack (redis, mongodb, then the two clusters)
	@for db in $(SINGLE); do echo "==> single-node/$$db"; (cd single-node/$$db && docker compose up -d) || exit 1; done

down: ## stop everything (volumes are kept)
	@for db in $(SINGLE) ; do (cd single-node/$$db && docker compose down) || true; done
	@for db in $(CLUSTER); do (cd cluster/$$db && docker compose down) || true; done

status: ## container state, and the two topology checkers when their stacks are up
	@docker ps --filter name='redis-\|mongodb-\|mongo-' --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
	@echo
	@if docker compose -f cluster/redis/docker-compose.yml ps --status running -q 2>/dev/null | grep -q .; then \
		bash cluster/redis/scripts/check-redis-ha.sh || true; fi
	@if docker compose -f cluster/mongodb/docker-compose.yml ps --status running -q 2>/dev/null | grep -q .; then \
		bash cluster/mongodb/scripts/check-replica.sh || true; fi

logs: ## tail one service: make logs SVC=redis-0 FILE=cluster/redis/docker-compose.yml
	@test -n "$(SVC)" && test -n "$(FILE)" || { echo "usage: make logs SVC=redis-0 FILE=cluster/redis/docker-compose.yml"; exit 2; }
	@docker compose -f $(FILE) logs -f --tail=100 $(SVC)

clean: ## stop and remove volumes - DESTROYS DATA
	@printf 'this deletes every nosql volume. type yes: '; read -r a; [ "$$a" = yes ] || exit 1
	@for db in $(SINGLE); do (cd single-node/$$db && docker compose down -v) || true; done
	@for db in $(CLUSTER); do (cd cluster/$$db && docker compose down -v) || true; done

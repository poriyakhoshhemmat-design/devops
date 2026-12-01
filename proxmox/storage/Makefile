SHELL := /bin/bash

.PHONY: help validate audit ceph zfs datastores report

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-12s\033[0m %s\n", $$1, $$2}'

validate: ## shellcheck + syntax check for every script here
	@shellcheck --severity=warning scripts/*.sh config/*.sh && echo "shellcheck: ok"
	@for f in scripts/*.sh config/*.sh; do bash -n "$$f" || exit 1; done && echo "bash syntax: ok"

audit: ceph zfs report ## all read-only storage health checks

ceph: ## ceph health summary (skips if ceph is absent)
	@./scripts/ceph-health.sh || true

zfs: ## zfs pool health summary (skips if zfs is absent)
	@./scripts/zfs-health.sh || true

datastores: ## pbs datastore usage
	@proxmox-backup-manager datastore list 2>/dev/null || echo "SKIP: proxmox-backup-manager not installed"

report: ## storages + backup coverage per guest
	@./scripts/storage-report.sh || true

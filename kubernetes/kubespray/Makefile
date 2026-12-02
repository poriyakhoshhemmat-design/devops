SHELL := /bin/bash
# Kubespray is used as a pinned checkout, not vendored: `make get` clones it at
# KUBESPRAY_VERSION into .kubespray/ (gitignored), so the repo stays readable and the
# version is explicit.
KUBESPRAY_VERSION ?= v2.26.0
KUBESPRAY_DIR ?= .kubespray
INVENTORY ?= inventory/prod
ANSIBLE ?= ansible-playbook
PYTHON ?= python3
SHELLCHECK ?= shellcheck

KUBESPRAY_REPO := https://github.com/kubernetes-sigs/kubespray.git
PLAYBOOK := $(KUBESPRAY_DIR)/cluster.yml

.PHONY: help validate get prepare-offline verify-offline diff facts cluster scale upgrade remove-node shell clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

validate: ## offline checks: inventory, offline.yml contract with Nexus, scripts
	@$(PYTHON) scripts/check-offline-contract.py
	@$(SHELLCHECK) --severity=warning scripts/*.sh && echo "  shellcheck: ok"
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"
	@echo "kubespray: config checks passed (nothing was installed)"

get: ## clone kubespray at the pinned version into .kubespray/
	@if [ -d "$(KUBESPRAY_DIR)/.git" ]; then \
		cd $(KUBESPRAY_DIR) && git fetch --tags --depth=1 origin $(KUBESPRAY_VERSION) && git checkout -q $(KUBESPRAY_VERSION); \
	else \
		git clone --depth=1 --branch $(KUBESPRAY_VERSION) $(KUBESPRAY_REPO) $(KUBESPRAY_DIR); \
	fi
	@cd $(KUBESPRAY_DIR) && git describe --tags --always

prepare-offline: ## mirror binaries + images into Nexus (dry-run unless APPLY=1)
	@./scripts/mirror-to-nexus.sh $(if $(filter 1,$(APPLY)),--apply,)

verify-offline: ## prove every binary and image the cluster needs is already in Nexus
	@./scripts/verify-offline.sh

diff: ## ansible --diff for the cluster playbook (no changes applied)
	@test -d $(KUBESPRAY_DIR) || { echo "run 'make get' first"; exit 2; }
	@cd $(KUBESPRAY_DIR) && $(ANSIBLE) -i ../$(INVENTORY)/hosts.yaml cluster.yml --diff --check

facts: ## gather node facts, print nothing that changes
	@test -d $(KUBESPRAY_DIR) || { echo "run 'make get' first"; exit 2; }
	@cd $(KUBESPRAY_DIR) && $(ANSIBLE) -i ../$(INVENTORY)/hosts.yaml facts.yml

cluster: get verify-offline ## install or converge the cluster (idempotent)
	@cd $(KUBESPRAY_DIR) && $(ANSIBLE) -i ../$(INVENTORY)/hosts.yaml cluster.yml -b

scale: get ## apply inventory changes (add/remove workers) without reinstalling
	@cd $(KUBESPRAY_DIR) && $(ANSIBLE) -i ../$(INVENTORY)/hosts.yaml scale.yml -b

upgrade: get ## rolling upgrade to kube_version in group_vars (one node at a time)
	@cd $(KUBESPRAY_DIR) && $(ANSIBLE) -i ../$(INVENTORY)/hosts.yaml upgrade-cluster.yml -b --limit 'kube_control_plane:&first,!k8s_cluster'

remove-node: get ## remove one node (NODE=wk-03 CONFIRM=yes) - drains, deletes, resets
	@test -n "$(NODE)" || { echo "usage: make remove-node NODE=wk-03 CONFIRM=yes"; exit 2; }
	@test "$(CONFIRM)" = "yes" || { echo "refusing: pass CONFIRM=yes (this deletes the node's pods and its local data)"; exit 2; }
	@printf 'removing %s: drain -> delete node -> reset kubelet/etcd\n' "$(NODE)"
	@cd $(KUBESPRAY_DIR) && $(ANSIBLE) -i ../$(INVENTORY)/hosts.yaml remove-node.yml -b -e node=$(NODE) -e reset_nodes=true

shell: ## print the ansible command for a playbook without running it
	@echo "cd $(KUBESPRAY_DIR) && $(ANSIBLE) -i ../$(INVENTORY)/hosts.yaml <playbook> -b"

clean: ## remove the pinned kubespray checkout
	@rm -rf $(KUBESPRAY_DIR)

SHELL := /bin/bash
PLAYBOOKS := playbooks
INVENTORY := inventory/hosts.yml
PLAN ?= site
TF_DIR := terraform/envs/lab
TOFU ?= tofu
ANSIBLE_PLAYBOOK ?= ansible-playbook

.PHONY: help lint syntax site harden docker k8s swarm monitoring check ping init plan apply fmt tf-validate clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-14s\033[0m %s\n", $$1, $$2}'

lint: syntax tf-validate ## everything that can be checked without a lab

syntax: ## ansible syntax-check every playbook
	@for p in $(PLAYBOOKS)/*.yml; do \
		printf '%-30s' "$$p"; \
		if $(ANSIBLE_PLAYBOOK) --syntax-check -i $(INVENTORY) "$$p" >/tmp/sx.log 2>&1; then echo "ok"; \
		else echo "FAILED"; cat /tmp/sx.log; exit 1; fi; \
	done

ping: ## connectivity check against every host
	ansible all -i $(INVENTORY) -m ping

site: ## converge the whole lab (harden -> docker -> k8s prep -> swarm -> monitoring)
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) $(PLAYBOOKS)/site.yml

harden: ## baseline security only
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) $(PLAYBOOKS)/harden.yml

docker: ## container engine on docker hosts
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) $(PLAYBOOKS)/docker.yml

k8s: ## kubernetes node prerequisites (no bootstrap)
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) $(PLAYBOOKS)/k8s-prep.yml

swarm: ## docker swarm init/join
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) $(PLAYBOOKS)/swarm.yml

monitoring: ## deploy the observability stack to the monitoring host
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) $(PLAYBOOKS)/monitoring.yml

check: ## read-only verification of the whole lab
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) $(PLAYBOOKS)/verify.yml

diff: ## dry-run the chosen playbook (make diff PLAN=harden)
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) $(PLAYBOOKS)/$(PLAN).yml --check --diff

init: ## terraform init
	cd $(TF_DIR) && $(TOFU) init

plan: ## terraform plan
	cd $(TF_DIR) && $(TOFU) plan

apply: ## terraform apply
	cd $(TF_DIR) && $(TOFU) apply

fmt: ## terraform fmt + validate
	$(TOFU) fmt -recursive terraform
	cd $(TF_DIR) && $(TOFU) validate

tf-validate: ## tofu validate without credentials
	@cd $(TF_DIR) && $(TOFU) init -backend=false -input=false >/dev/null && $(TOFU) validate

clean: ## remove terraform local state/cache (does not destroy VMs)
	rm -rf $(TF_DIR)/.terraform $(TF_DIR)/.terraform.lock.hcl terraform/modules/vm/.terraform

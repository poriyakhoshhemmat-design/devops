SHELL := /bin/bash
INVENTORY := inventory/hosts.yml
ANSIBLE_PLAYBOOK ?= ansible-playbook
ANSIBLE ?= ansible

.PHONY: help syntax ping site harden docker k8s swarm monitoring check diff vault-list

help: ## show this help
	@grep -hE '^[a-zA-Z_/-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-14s\033[0m %s\n", $$1, $$2}'

syntax: ## --syntax-check every playbook
	@for p in playbooks/*.yml; do \
		printf '%-30s' "$$p"; \
		if $(ANSIBLE_PLAYBOOK) --syntax-check -i $(INVENTORY) "$$p" >/tmp/sx.log 2>&1; then echo ok; \
		else echo FAILED; cat /tmp/sx.log; exit 1; fi; \
	done

ping: ## connectivity check on every host
	$(ANSIBLE) all -i $(INVENTORY) -m ping

site: ## full converge: harden -> docker -> k8s prep -> swarm -> monitoring
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) playbooks/site.yml

harden: ## baseline security only
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) playbooks/harden.yml

docker: ## container engine on docker hosts
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) playbooks/docker.yml

k8s: ## kubernetes node prerequisites (no cluster bootstrap)
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) playbooks/k8s-prep.yml

swarm: ## docker swarm init/join
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) playbooks/swarm.yml

monitoring: ## deploy observability/prometheus-stack to the monitoring host
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) playbooks/monitoring.yml

check: ## read-only verification
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) playbooks/verify.yml

diff: ## dry run (make diff PLAN=harden [LIMIT=cp1])
	$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) playbooks/$(or $(PLAN),site).yml --check --diff $(if $(LIMIT),--limit $(LIMIT),)

vault-list: ## list encrypted variable files, if any
	@find . -name '*.vault*' -o -name 'vault.yml' | head

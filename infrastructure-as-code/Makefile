SHELL := /bin/bash
TOFU ?= tofu

.PHONY: help provision configure check validate validate-ansible validate-terraform fmt destroy

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-20s\033[0m %s\n", $$1, $$2}'

# ---- the two halves, in order -------------------------------------------
provision: ## create the VMs (terraform/)
	@$(MAKE) -C terraform init
	@$(MAKE) -C terraform apply

configure: ## configure the hosts (ansible/)
	@$(MAKE) -C ansible site

check: ## read-only verification of every host
	@$(MAKE) -C ansible check

# ---- gates (no credentials or hosts required) ---------------------------
validate: validate-terraform validate-ansible ## everything checkable without a lab

validate-terraform: ## tofu validate + format check
	@$(MAKE) -C terraform validate
	@$(MAKE) -C terraform fmt

validate-ansible: ## --syntax-check every playbook
	@$(MAKE) -C ansible syntax

fmt: ## canonical terraform formatting
	@$(MAKE) -C terraform fmt

destroy: ## destroy every VM
	@$(MAKE) -C terraform destroy

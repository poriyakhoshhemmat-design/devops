SHELL := /bin/bash
TOFU ?= tofu

.PHONY: help provision configure check fmt destroy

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
fmt: ## canonical terraform formatting
	@$(MAKE) -C terraform fmt

destroy: ## destroy every VM
	@$(MAKE) -C terraform destroy

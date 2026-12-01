SHELL := /bin/bash
TF_DIR := envs/lab
TOFU ?= tofu
TFVARS ?= terraform.tfvars

.PHONY: help init plan apply destroy output validate fmt clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-12s\033[0m %s\n", $$1, $$2}'

init: ## init provider and backend
	cd $(TF_DIR) && $(TOFU) init

plan: ## plan the lab (needs credentials + tfvars)
	cd $(TF_DIR) && $(TOFU) plan

apply: ## apply the lab
	cd $(TF_DIR) && $(TOFU) apply

destroy: ## destroy every VM (asks for confirmation)
	cd $(TF_DIR) && $(TOFU) destroy

output: ## print hostname -> address map for the Ansible inventory
	cd $(TF_DIR) && $(TOFU) output -json inventory | python3 -m json.tool

validate: ## init -backend=false + validate, no credentials required
	cd $(TF_DIR) && $(TOFU) init -backend=false -input=false >/dev/null && $(TOFU) validate

fmt: ## canonical format for every .tf file
	$(TOFU) fmt -recursive .
	$(TOFU) fmt -check -recursive . && echo "formatting clean"

clean: ## remove local provider cache and lock file
	rm -rf $(TF_DIR)/.terraform $(TF_DIR)/.terraform.lock.hcl modules/vm/.terraform

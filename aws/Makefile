# aws — validation and operations
#
# Nothing here applies to an account without credentials, and the scripts say so with
# exit code 2 rather than pretending. The static gates are real: `tofu validate` resolves
# the actual AWS provider schema, which is what catches a wrong attribute name.
TOFU ?= tofu
PYTHON ?= python3
ENV ?= prod
TF_DIR := terraform
ENV_DIR := $(TF_DIR)/environments/$(ENV)

.PHONY: help validate validate-fmt validate-tf validate-policies validate-audit validate-shell preflight plan apply destroy-lock cost-report

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-22s\033[0m %s\n", $$1, $$2}'

validate: validate-shell validate-policies validate-tf validate-audit validate-fmt ## everything static
	@echo "aws: all static checks passed (nothing was applied)"

validate-fmt: ## canonical HCL formatting
	@$(TOFU) fmt -check -recursive $(TF_DIR) && echo "  fmt: ok"

validate-tf: ## tofu validate against the real AWS provider (no credentials needed)
	@echo "== $(ENV) composition"
	@cd $(ENV_DIR) && $(TOFU) init -backend=false -input=false >/dev/null && $(TOFU) validate
	@echo "== modules"
	@for m in $(TF_DIR)/modules/*/; do \
		printf '  %-42s ' "$$m"; \
		cd "$$m" && $(TOFU) init -backend=false -input=false >/dev/null 2>&1 && $(TOFU) validate >/dev/null && echo ok; \
		cd - >/dev/null; \
	done

validate-policies: ## SCP/IAM/bucket policies: valid JSON + the properties that matter
	@$(PYTHON) scripts/check-policies.py

validate-audit: ## static foot-guns in the terraform (NAT, open CIDRs, missing prevent_destroy)
	@bash scripts/audit-terraform.sh

validate-shell: ## bash -n + shellcheck
	@for f in scripts/*.sh; do bash -n "$$f"; done
	@if command -v shellcheck >/dev/null 2>&1; then shellcheck -S warning scripts/*.sh && echo "  shellcheck: clean"; \
	 else echo "  shellcheck not installed: syntax only"; fi

preflight: ## who am I, in which account, in which region (exits 2 without credentials)
	@bash scripts/preflight.sh

plan: ## tofu plan; requires credentials and a real prod.tfvars
	@test -f $(ENV_DIR)/$(ENV).tfvars || { echo "missing $(ENV_DIR)/$(ENV).tfvars (copy the example)"; exit 2; }
	@cd $(ENV_DIR) && $(TOFU) init -input=false && $(TOFU) plan -var-file=$(ENV).tfvars -out=$(ENV).plan

apply: ## apply a saved plan - never `apply` without reviewing it first
	@test -f $(ENV_DIR)/$(ENV).plan || { echo "no saved plan: run 'make plan' and read it"; exit 2; }
	@cd $(ENV_DIR) && $(TOFU) apply $(ENV).plan

destroy-lock: ## break a stuck DynamoDB state lock (asks for the lock id)
	@echo "aws dynamodb delete-item --table-id k8s-lock ... - see runbooks/state-lock.md"

cost-report: ## what the network module creates, and what it costs per month
	@bash scripts/audit-terraform.sh --cost

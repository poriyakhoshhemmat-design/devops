# gcp — validation and operations
TOFU ?= tofu
PYTHON ?= python3
ENV ?= prod
TF_DIR := terraform
ENV_DIR := $(TF_DIR)/environments/$(ENV)

.PHONY: help validate validate-fmt validate-tf validate-policies validate-shell preflight plan apply budget-report

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-22s\033[0m %s\n", $$1, $$2}'

validate: validate-shell validate-policies validate-tf validate-fmt ## everything static
	@echo "gcp: all static checks passed (nothing was applied)"

validate-fmt: ## canonical HCL formatting
	@$(TOFU) fmt -check -recursive $(TF_DIR) && echo "  fmt: ok"

validate-tf: ## tofu validate against the real google provider (no credentials needed)
	@echo "== $(ENV) composition"
	@cd $(ENV_DIR) && $(TOFU) init -backend=false -input=false >/dev/null && $(TOFU) validate
	@echo "== modules"
	@for m in $(TF_DIR)/modules/*/; do \
		printf '  %-40s ' "$$m"; \
		cd "$$m" && $(TOFU) init -backend=false -input=false >/dev/null 2>&1 && $(TOFU) validate >/dev/null && echo ok; \
		cd - >/dev/null; \
	done

validate-policies: ## org policies: known constraints, effective rules, nothing silently dryRun
	@$(PYTHON) scripts/check-org-policies.py

validate-shell: ## bash -n + shellcheck
	@for f in scripts/*.sh; do bash -n "$$f"; done
	@if command -v shellcheck >/dev/null 2>&1; then shellcheck -S warning scripts/*.sh && echo "  shellcheck: clean"; \
	 else echo "  shellcheck not installed: syntax only"; fi

preflight: ## who am I, in which project, with which credential type
	@bash scripts/preflight.sh

plan: ## tofu plan; needs credentials and a real prod.tfvars
	@test -f $(ENV_DIR)/$(ENV).tfvars || { echo "missing $(ENV_DIR)/$(ENV).tfvars (copy the example)"; exit 2; }
	@cd $(ENV_DIR) && $(TOFU) init -input=false && $(TOFU) plan -var-file=$(ENV).tfvars -out=$(ENV).plan

apply: ## apply a reviewed plan (never apply without reading it)
	@test -f $(ENV_DIR)/$(ENV).plan || { echo "no saved plan: run 'make plan' and read it"; exit 2; }
	@cd $(ENV_DIR) && $(TOFU) apply $(ENV).plan

budget-report: ## projects, labels and monthly budget state
	@bash -c 'command -v gcloud >/dev/null || { echo "gcloud not installed"; exit 2; }; \
		gcloud projects list --format="table(projectId,name,labels.environment,labels.owner)"'

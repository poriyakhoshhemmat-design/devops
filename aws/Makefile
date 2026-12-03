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

.PHONY: help preflight plan apply destroy-lock cost-report

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-22s\033[0m %s\n", $$1, $$2}'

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

cost-report: ## what the network module creates, and reading order for the cost lines
	@echo "the six non-compute line items (NAT \$33/mo, cross-AZ, CloudWatch, endpoints, EBS,"
	@echo "data transfer) are itemised in docs/05-cost.md - read that before you apply

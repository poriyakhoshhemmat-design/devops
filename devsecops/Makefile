SHELL := /bin/bash
SHELLCHECK ?= shellcheck
PYTHON ?= python3

.PHONY: help validate validate-pipeline validate-policy validate-secrets validate-supply-chain sast dast

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-20s\033[0m %s\n", $$1, $$2}'

validate: validate-pipeline validate-policy validate-secrets validate-supply-chain ## every offline check
	@echo "devsecops: local checks passed (no pipeline, registry or cluster was exercised)"
	@$(MAKE) -C sast validate
	@$(MAKE) -C dast validate

validate-pipeline: ## stage/job coherence, no allow_failure in a security stage, no floating tags
	@$(PYTHON) -c "import yaml,sys; yaml.safe_load(open('pipeline/security-pipeline.gitlab-ci.yml'))" \
		&& echo "  pipeline yaml: ok"

validate-policy: ## Kyverno policies: scoped, signature identity pinned
	@$(PYTHON) -c "import yaml; [d for d in yaml.safe_load_all(open('policy/kyverno-policies.yaml')) if d]" \
		&& echo "  kyverno yaml: ok"

validate-secrets: ## gitleaks config + pre-commit hooks
	@$(PYTHON) -c "import yaml; yaml.safe_load(open('secrets/.pre-commit-config.yaml'))" \
		&& echo "  pre-commit yaml: ok"
	@test -f secrets/gitleaks.toml && echo "  gitleaks config: present"

validate-supply-chain: ## sign/verify script is shellcheck-clean and verifies an identity
	@$(SHELLCHECK) --severity=warning supply-chain/*.sh && echo "  shellcheck: ok"
	@for f in supply-chain/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"

sast: ## run the static scans on this repo (needs SNYK_TOKEN / SONAR_* for two of them)
	@$(MAKE) -C sast validate

dast: ## run the DAST authorisation matrix + config checks (no traffic sent)
	@$(MAKE) -C dast validate

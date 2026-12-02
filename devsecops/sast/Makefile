SHELL := /bin/bash
SHELLCHECK ?= shellcheck
PYTHON ?= python3

.PHONY: help validate validate-shell validate-config validate-trivy validate-snyk validate-sonar \
        trivy snyk code sonar gate

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------------------
# Validation: everything that can be proven without a scanner, a token or a server.
# ---------------------------------------------------------------------------
validate: validate-shell validate-config ## all offline checks
	@echo "sast: all offline checks passed"
	@echo "note: snyk/sonarqube were not executed (no token, no server) - see their READMEs"

validate-shell: ## shellcheck + bash -n on every script
	@$(SHELLCHECK) --severity=warning trivy/scripts/*.sh snyk/scripts/*.sh \
		sonarqube/scripts/*.sh sonarqube/config/*.sh && echo "  shellcheck: ok"
	@for f in trivy/scripts/*.sh snyk/scripts/*.sh sonarqube/scripts/*.sh sonarqube/config/*.sh; do \
		bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"

validate-config: ## YAML/JSON/TSV/properties parse, plus structural checks
	@$(PYTHON) -c "import yaml,sys; yaml.safe_load(open('trivy/config/trivy.yaml'))" \
		&& echo "  trivy.yaml: ok"
	@$(PYTHON) -c "import yaml,sys; yaml.safe_load(open('trivy/config/.trivyignore.yaml'))" \
		&& echo "  .trivyignore.yaml: ok"
	@$(PYTHON) -c "import yaml,sys; yaml.safe_load(open('snyk/config/.snyk'))" \
		&& echo "  .snyk: ok"
	@docker compose -f sonarqube/config/docker-compose.yml config -q && echo "  sonarqube compose: ok"
	@$(PYTHON) scripts/check-configs.py

# ---------------------------------------------------------------------------
# Per-tool entry points. Each prints SKIP (exit 0) when its prerequisite is missing,
# except snyk/sonarqube which exit 2 - a missing token must not look like a pass.
# ---------------------------------------------------------------------------
trivy: ## run trivy on this repo (path=.. by default)
	@trivy/scripts/trivy-scan.sh fs ${TARGET:-..}

snyk: ## SCA gate (needs SNYK_TOKEN)
	@snyk/scripts/snyk-scan.sh --mode test ${TARGET:-..}

code: ## Snyk Code, static analysis of our own code (needs SNYK_TOKEN)
	@snyk/scripts/snyk-scan.sh --mode code ${TARGET:-..}

sonar: ## sonarqube scan + gate (needs SONAR_HOST_URL, SONAR_TOKEN)
	@sonarqube/scripts/sonar-scan.sh ${TARGET:-../..}

gate: ## re-read the SonarQube quality gate verdict
	@sonarqube/scripts/quality-gate.sh

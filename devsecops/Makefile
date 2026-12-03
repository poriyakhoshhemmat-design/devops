SHELL := /bin/bash
SHELLCHECK ?= shellcheck
PYTHON ?= python3

.PHONY: help sast dast

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-20s\033[0m %s\n", $$1, $$2}'

sast: ## run the static scans on this repo (needs SNYK_TOKEN / SONAR_* for two of them)
	@$(MAKE) -C sast validate

dast: ## run the DAST authorisation matrix + config checks (no traffic sent)
	@$(MAKE) -C dast validate

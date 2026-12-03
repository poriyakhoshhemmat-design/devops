SHELL := /bin/bash
K8S_VERSION ?= 1.30.0
PROMTOOL ?= promtool
KUBECONFORM ?= kubeconform
KUSTOMIZE ?= kustomize
TOFU ?= tofu

OBS := observability/prometheus-stack
ZBX := observability/zabbix
ELK := observability/elk-stack
K8S := kubernetes
CI := ci-templates
DB := relational
NOSQL := nosql
IAC := infrastructure-as-code
PROX := proxmox
SILO := object-storage/silo
NEXUS := nexus
HELM := helm
DEVSECOPS := devsecops
SAST := devsecops/sast
DAST := devsecops/dast

.PHONY: help validate \
        validate-observability validate-zabbix validate-elk validate-k8s validate-kubespray validate-helm validate-ci validate-db validate-iac validate-proxmox validate-silo validate-nexus \
        validate-devsecops validate-sast validate-dast \
        up-observability up-zabbix up-elk pg-up pg-status galera-up galera-status clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-26s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------------------
# Every gate that can run without a cluster, credentials or registry access.
# CI should run exactly this target.
# ---------------------------------------------------------------------------
validate: validate-observability validate-zabbix validate-elk validate-db validate-k8s validate-kubespray validate-helm validate-ci validate-iac validate-proxmox validate-silo validate-nexus validate-devsecops validate-sast validate-dast ## run every validation gate in the repo

validate-observability: ## compose model, prometheus config + rules, dashboard, scripts
	@test -f $(OBS)/.env || cp $(OBS)/.env.example $(OBS)/.env
	@docker compose --env-file $(OBS)/.env -f $(OBS)/docker-compose.yml config -q && echo "  compose: ok"
	@$(PROMTOOL) check config $(OBS)/prometheus/prometheus.yml 2>&1 | grep -E "SUCCESS|FAILED"
	@$(PROMTOOL) check rules $(OBS)/prometheus/rules/*.yml | grep -cE "SUCCESS" | xargs -I{} echo "  rule files ok: {}"
	@python3 -m json.tool $(OBS)/grafana/dashboards/node-overview.json >/dev/null && echo "  dashboard json: ok"
	@shellcheck --severity=warning $(OBS)/scripts/*.sh && echo "  shellcheck: ok"
	@$(OBS)/scripts/gen-alertmanager.sh >/dev/null 2>&1 && echo "  alertmanager render: ok"

validate-db: ## relational: compose model (both stacks + profile), 21 rules, scripts
	@test -f $(DB)/.env || cp $(DB)/.env.example $(DB)/.env
	@docker compose --env-file $(DB)/.env -f $(DB)/cluster/postgres/docker-compose.yml config -q && echo "  postgres compose: ok"
	@docker compose --env-file $(DB)/.env -f $(DB)/cluster/mariadb/docker-compose.yml config -q && echo "  galera compose: ok"
	@docker compose --env-file $(DB)/.env -f $(DB)/cluster/mariadb/docker-compose.yml --profile proxy config -q && echo "  galera proxy profile: ok"
	@$(PROMTOOL) check rules $(DB)/cluster/postgres/alerts.yml $(DB)/cluster/mariadb/alerts.yml | grep -E "SUCCESS|FAILED"
	@shellcheck --severity=warning $(DB)/cluster/postgres/scripts/*.sh $(DB)/cluster/postgres/init/*.sh $(DB)/cluster/mariadb/scripts/*.sh && echo "  shellcheck: ok"
	@$(MAKE) -C $(NOSQL) validate >/dev/null && echo "  nosql: compose model + shellcheck ok"

validate-helm: ## values/README/registry/pin checks; renders against real charts when helm+network allow
	@python3 $(HELM)/scripts/check-charts.py
	@if command -v helm >/dev/null 2>&1; then \
		echo "  helm found - run 'make helm-render' to template every release against upstream"; \
	else echo "  helm not installed - structural checks only"; fi

helm-render: ## helm template every release against the real upstream charts (needs network)
	@test -d $(HELM) || exit 1
	@cd $(HELM) && helmfile -e prod template >/dev/null && echo "  all releases render"

validate-kubespray: ## the Nexus <-> nginx <-> offline.yml port contract + inventory invariants
	@python3 $(K8S)/kubespray/scripts/check-offline-contract.py
	@shellcheck --severity=warning $(K8S)/kubespray/scripts/*.sh && echo "  shellcheck: ok"

validate-k8s: ## render overlays and schema-validate every object
	@$(KUSTOMIZE) build $(K8S)/apps/overlays/prod | $(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION)
	@$(KUSTOMIZE) build $(K8S)/apps/overlays/staging | $(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION)
	@$(KUSTOMIZE) build $(K8S)/platform | $(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION)
	@$(KUBECONFORM) -strict -summary -ignore-missing-schemas $(K8S)/addons/cert-manager/cluster-issuer-*.yaml
	@shellcheck --severity=warning $(K8S)/bootstrap/*.sh && echo "  shellcheck: ok"
	@ansible-playbook --syntax-check -i /dev/null $(K8S)/bootstrap/preflight.yml >/dev/null && echo "  ansible preflight: ok"

validate-ci: ## component shape, inline shell, yaml
	@bash $(CI)/scripts/validate.sh

validate-iac: ## ansible syntax (7 playbooks) + tofu validate + fmt check
	@cd $(IAC)/ansible && for p in playbooks/*.yml; do \
		printf '  ansible %-18s' "$$(basename $$p)"; \
		if ansible-playbook --syntax-check -i inventory/hosts.yml "$$p" >/tmp/sx.log 2>&1; then echo ok; \
		else echo FAILED; cat /tmp/sx.log; exit 1; fi; \
	done
	@cd $(IAC)/terraform/envs/lab && $(TOFU) init -backend=false -input=false >/dev/null && $(TOFU) validate
	@$(TOFU) fmt -check -recursive $(IAC)/terraform && echo "  tofu fmt: clean"

validate-proxmox: ## docs/config/script gates for the PVE + PBS + wireguard section
	@shellcheck --severity=warning $(PROX)/scripts/*.sh $(PROX)/storage/scripts/*.sh $(PROX)/storage/config/*.sh $(PROX)/wireguard/scripts/*.sh && echo "  shellcheck: ok"
	@for f in $(PROX)/scripts/*.sh $(PROX)/storage/scripts/*.sh $(PROX)/storage/config/*.sh $(PROX)/wireguard/scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"
	@$(PROX)/scripts/check-configs.sh | tail -1
	@$(PROX)/wireguard/scripts/wg-audit.sh | tail -1

validate-silo: ## object storage scripts + policies + KES config
	@shellcheck --severity=warning $(SILO)/scripts/*.sh && echo "  shellcheck: ok"
	@for f in $(SILO)/scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"
	@for f in $(SILO)/config/policies/*.json $(SILO)/config/ilm/*.json; do python3 -m json.tool "$$f" >/dev/null || exit 1; done && echo "  json: ok"
	@python3 -c "import yaml; yaml.safe_load(open('$(SILO)/config/kes-config.yaml'))" && echo "  kes config: ok"
	@$(SILO)/scripts/silo-bootstrap.sh --dry-run >/dev/null 2>&1 && echo "  bootstrap dry-run: clean"

validate-devsecops: ## the security pipeline: stage/job coherence, scoped policies, pinned signature identity
	@python3 $(DEVSECOPS)/scripts/check-devsecops.py
	@shellcheck --severity=warning $(DEVSECOPS)/supply-chain/*.sh && echo "  shellcheck: ok"

validate-sast: ## shells + configs + "can this gate actually fail" checks
	@shellcheck --severity=warning $(SAST)/*/scripts/*.sh $(SAST)/sonarqube/config/*.sh && echo "  shellcheck: ok"
	@for f in $(SAST)/*/scripts/*.sh $(SAST)/sonarqube/config/*.sh; do bash -n "$$f" || exit 1; done
	@python3 $(SAST)/scripts/check-configs.py

validate-dast: ## shells + plans + the authorisation gate matrix (no traffic sent)
	@shellcheck --severity=warning $(DAST)/owasp-zap/scripts/*.sh && echo "  shellcheck: ok"
	@for f in $(DAST)/owasp-zap/scripts/*.sh; do bash -n "$$f" || exit 1; done
	@python3 $(DAST)/scripts/check-dast-configs.py
	@$(MAKE) -C $(DAST) scope-tests

validate-nexus: ## artifact repository scripts + Groovy provisioning structure
	@shellcheck --severity=warning $(NEXUS)/scripts/*.sh && echo "  shellcheck: ok"
	@for f in $(NEXUS)/scripts/*.sh; do bash -n "$$f" || exit 1; done && echo "  bash syntax: ok"
	@python3 $(NEXUS)/scripts/check-groovy.py $(NEXUS)/config/repos.groovy

# ---------------------------------------------------------------------------
# Convenience entry points (each project also has its own Makefile)
# ---------------------------------------------------------------------------
up-observability: ## start Prometheus + Alertmanager + Grafana + Loki
	@$(MAKE) -C $(OBS) up

up-zabbix: ## start Zabbix (postgres + server + web + agent)
	@$(MAKE) -C $(ZBX) up

up-elk: ## start Elasticsearch + Kibana + Logstash + Filebeat
	@$(MAKE) -C $(ELK) up

validate-zabbix: ## compose + server/agent config consistency + shellcheck
	@test -f $(ZBX)/.env || cp $(ZBX)/.env.example $(ZBX)/.env
	@docker compose --env-file $(ZBX)/.env -f $(ZBX)/config/docker-compose.yml config -q && echo "  zabbix compose: ok"
	@python3 $(ZBX)/scripts/check-configs.py

validate-elk: ## compose + ILM/template/pipeline structure + shellcheck
	@test -f $(ELK)/.env || cp $(ELK)/.env.example $(ELK)/.env
	@docker compose --env-file $(ELK)/.env -f $(ELK)/config/docker-compose.yml config -q && echo "  elk compose: ok"
	@python3 $(ELK)/scripts/check-configs.py

pg-up: ## start PostgreSQL primary + streaming replica
	@$(MAKE) -C $(DB) pg-up

pg-status: ## replication state, lag, inactive slots
	@$(MAKE) -C $(DB) pg-status

galera-up: ## start the MariaDB Galera cluster
	@$(MAKE) -C $(DB) galera-up

galera-status: ## wsrep membership, queue, flow control
	@$(MAKE) -C $(DB) galera-status

trivy-scan: ## scan this repo with trivy (no account needed; the only one that always runs)
	@$(SAST)/trivy/scripts/trivy-scan.sh fs .

nexus-audit: ## read-only artifact repository health (needs NEXUS_ADMIN_PASSWORD)
	@$(NEXUS)/scripts/nexus-audit.sh

silo-audit: ## read-only object storage health + replication lag
	@$(SILO)/scripts/silo-audit.sh

proxmox-audit: ## read-only PVE cluster + ceph + pbs health report
	@$(PROX)/scripts/cluster-audit.sh

clean: ## stop everything and remove generated local state
	@$(MAKE) -C $(OBS) down 2>/dev/null || true
	@$(MAKE) -C $(DB) clean 2>/dev/null || true
	@rm -f $(OBS)/.env $(DB)/.env $(OBS)/alertmanager/alertmanager.yml
	@rm -rf $(IAC)/terraform/envs/lab/.terraform $(IAC)/terraform/envs/lab/.terraform.lock.hcl
	@echo "local state removed"

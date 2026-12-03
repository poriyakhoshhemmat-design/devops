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

.PHONY: help \
        validate-observability validate-zabbix validate-elk validate-k8s validate-kubespray validate-helm validate-ci validate-db validate-iac validate-proxmox validate-silo validate-nexus \
        validate-devsecops validate-sast validate-dast \
        up-observability up-zabbix up-elk pg-up pg-status galera-up galera-status clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-26s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------------------
# Every gate that can run without a cluster, credentials or registry access.
# CI should run exactly this target.
# ---------------------------------------------------------------------------
helm-render: ## helm template every release against the real upstream charts (needs network)
	@test -d $(HELM) || exit 1
	@cd $(HELM) && helmfile -e prod template >/dev/null && echo "  all releases render"

validate-k8s: ## render overlays and schema-validate every object
	@$(KUSTOMIZE) build $(K8S)/apps/overlays/prod | $(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION)
	@$(KUSTOMIZE) build $(K8S)/apps/overlays/staging | $(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION)
	@$(KUSTOMIZE) build $(K8S)/platform | $(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION)
	@$(KUBECONFORM) -strict -summary -ignore-missing-schemas $(K8S)/addons/cert-manager/cluster-issuer-*.yaml
	@shellcheck --severity=warning $(K8S)/bootstrap/*.sh && echo "  shellcheck: ok"
	@ansible-playbook --syntax-check -i /dev/null $(K8S)/bootstrap/preflight.yml >/dev/null && echo "  ansible preflight: ok"

# ---------------------------------------------------------------------------
# Convenience entry points (each project also has its own Makefile)
# ---------------------------------------------------------------------------
up-observability: ## start Prometheus + Alertmanager + Grafana + Loki
	@$(MAKE) -C $(OBS) up

up-zabbix: ## start Zabbix (postgres + server + web + agent)
	@$(MAKE) -C $(ZBX) up

up-elk: ## start Elasticsearch + Kibana + Logstash + Filebeat
	@$(MAKE) -C $(ELK) up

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

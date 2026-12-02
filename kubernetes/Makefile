SHELL := /bin/bash
KUBECONFORM ?= kubeconform
KUSTOMIZE ?= kustomize
OVERLAY ?= staging
K8S_VERSION ?= 1.31.0
KUBECTL ?= kubectl
SHELLCHECK ?= shellcheck

.PHONY: help validate validate-manifests validate-kubeadm build diff apply platform manifests addons addons-ingress addons-certmanager addons-monitoring addons-metrics etcd-snapshot clean

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[1m%-24s\033[0m %s\n", $$1, $$2}'

validate: validate-manifests ## schema-validate manifests, addon values and rendered overlays
	@$(MAKE) --no-print-directory validate-kubeadm
	@echo "== yaml syntax =="
	@find kubeadm addons apps platform manifests -name '*.yaml' -o -name '*.yml' | while read -r f; do \
		python3 -c "import sys,yaml; list(yaml.safe_load_all(open('$$f')))" "$$f" || { echo "FAILED: $$f"; exit 1; }; \
	done && echo "yaml: ok"
	@echo "== kubernetes manifests (strict) =="
	@$(KUSTOMIZE) build apps/overlays/$(OVERLAY) | $(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION)
	@echo "== platform manifests (strict) =="
	@$(KUSTOMIZE) build platform/ 2>/dev/null | $(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION) || \
		$(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION) platform/namespaces.yaml platform/rbac/team-rbac.yaml platform/limits/team-quota.yaml

validate-manifests: ## the reference manifests: strict schema + every kustomization builds
	@echo "== manifests/ (strict) =="
	@$(KUBECONFORM) -strict -summary -kubernetes-version $(K8S_VERSION) \
		manifests/workloads/workloads.yaml manifests/ha/ha.yaml \
		manifests/routing/services.yaml manifests/routing/ingress-canary.yaml \
		manifests/rbac/rbac.yaml manifests/netpol/netpol.yaml
	@echo "== manifests/ (CRDs: schema skipped, shape only) =="
	@$(KUBECONFORM) -strict -ignore-missing-schemas -summary -kubernetes-version $(K8S_VERSION) \
		manifests/storage/storage.yaml manifests/observability/observability.yaml \
		manifests/autoscaling/autoscaling.yaml manifests/routing/httproute.yaml \
		manifests/security/hardened.yaml
	@echo "== every manifests/ kustomization renders =="
	@for d in workloads ha routing rbac netpol storage observability autoscaling; do \
		$(KUSTOMIZE) build "manifests/$$d" >/dev/null || { echo "FAILED: manifests/$$d"; exit 1; }; done && echo "kustomize: ok"

validate-kubeadm: ## kubeadm config validate (real binary) + audit policy + shellcheck
	@$(MAKE) -C kubeadm --no-print-directory validate SHELLCHECK=$(SHELLCHECK)

manifests: ## apply the reference set, in dependency order
	@for d in workloads ha routing rbac netpol storage; do \
		echo "==> manifests/$$d"; $(KUBECTL) apply -k "manifests/$$d" || exit 1; done
	@echo "observability and autoscaling need the Prometheus Operator / KEDA CRDs - apply them by hand"

build: ## render an overlay to stdout (make build OVERLAY=prod)
	@$(KUSTOMIZE) build apps/overlays/$(OVERLAY)

diff: ## server-side diff for an overlay
	@$(KUSTOMIZE) build apps/overlays/$(OVERLAY) | $(KUBECTL) diff -f -

apply: ## apply the namespaces, then the overlay
	@$(KUBECTL) apply -f platform/namespaces.yaml
	@$(KUSTOMIZE) build platform/limits | $(KUBECTL) apply -f -
	@$(KUSTOMIZE) build apps/overlays/$(OVERLAY) | $(KUBECTL) apply -f -

platform: ## apply namespaces + quota only
	@$(KUBECTL) apply -f platform/namespaces.yaml
	@$(KUBECTL) apply -f platform/limits/team-quota.yaml

addons: addons-ingress addons-certmanager addons-metrics addons-monitoring ## install/upgrade every addon

addons-ingress: ## ingress-nginx
	helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx >/dev/null
	helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx -n ingress-nginx --create-namespace -f addons/ingress-nginx/values.yaml --wait

addons-certmanager: ## cert-manager + ClusterIssuers
	helm repo add jetstack https://charts.jetstack.io >/dev/null
	helm upgrade --install cert-manager jetstack/cert-manager -n cert-manager --create-namespace -f addons/cert-manager/values.yaml --wait
	kubectl apply -f addons/cert-manager/cluster-issuer-staging.yaml
	@echo "prod issuer needs a real ACME email - edit then: kubectl apply -f addons/cert-manager/cluster-issuer-prod.yaml"

addons-metrics: ## metrics-server (HPA + kubectl top)
	helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/ >/dev/null
	helm upgrade --install metrics-server metrics-server/metrics-server -n kube-system -f addons/metrics-server/values.yaml --wait

addons-monitoring: ## kube-prometheus-stack
	helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
	helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack -n monitoring --create-namespace -f addons/monitoring/values.yaml --wait --timeout 15m

etcd-snapshot: ## etcd snapshot on the first control plane (run there, not locally)
	ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
		--cacert=/etc/kubernetes/pki/etcd/ca.crt \
		--cert=/etc/kubernetes/pki/etcd/server.crt \
		--key=/etc/kubernetes/pki/etcd/server.key \
		snapshot save /var/backups/etcd-$$(date +%Y%m%d-%H%M%S).db

clean: ## remove rendered output
	@rm -rf .rendered

# kubeadm — the cluster lifecycle, phase by phase
#
# What a YAML parser cannot tell you: `kubeletExtraArgs` became a list in v1beta4, and
# `discovery.timeout` moved under `timeouts`. Read the configs with the kubeadm version you
# will actually run — `kubeadm config validate --config <file>` — not with an editor.
KUBEADM ?= kubeadm
SHELLCHECK ?= shellcheck
CONFIG_DIR := config
SCRIPTS := $(wildcard scripts/*.sh)
CONFIGS := $(wildcard $(CONFIG_DIR)/init-config.yaml $(CONFIG_DIR)/join-controlplane.yaml $(CONFIG_DIR)/join-worker.yaml)

.PHONY: preflight init join-cp join-worker certs snapshot restore verify upgrade

preflight: ## audit this host (no changes)
	@sudo ./scripts/00-preflight.sh --check-only

init: ## CP=$(node ip): initialise the first control plane
	@test -n "$(CP)" || { echo "usage: make init CP=10.10.10.11"; exit 1; }
	@sudo ./scripts/01-init-control-plane.sh --config $(CONFIG_DIR)/init-config.yaml

join-cp: ## CP=$(node ip) KEY=$(certificate key): join a control plane
	@test -n "$(CP)" && test -n "$(KEY)" || { echo "usage: make join-cp CP=10.10.10.12 KEY=abc123"; exit 1; }
	@sudo ./scripts/02-join-control-plane.sh --advertise $(CP) --certificate-key $(KEY)

join-worker: ## IP=$(node ip) [LABELS="a=b c=d"]: join a worker
	@sudo ./scripts/03-join-worker.sh --node-ip $(IP) $(if $(LABELS),--labels "$(LABELS)")

certs: ## certificate survey
	@sudo ./scripts/04-certificates.sh check

snapshot: ## verified etcd snapshot + retention
	@sudo ./scripts/05-etcd-snapshot.sh --keep $(or $(KEEP),7)

restore: ## SNAP=/path/to/db: restore (destructive, asks for confirmation)
	@test -n "$(SNAP)" || { echo "usage: make restore SNAP=/var/backups/etcd/etcd-....db"; exit 1; }
	@sudo ./scripts/06-etcd-restore.sh --snapshot $(SNAP) --confirm

verify: ## the 12 cluster checks
	@./scripts/verify-cluster.sh $(if $(STRICT),--strict)

upgrade: ## TO=v1.31.4 [APPLY=1]: plan, or upgrade this node
	@sudo ./scripts/07-upgrade.sh --to $(TO) --node-type $(or $(TYPE),worker) $(if $(APPLY),--apply)

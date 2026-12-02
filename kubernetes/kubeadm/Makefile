# kubeadm — validation and operations
#
# The gate is `make validate`: it runs the REAL kubeadm binary against every config file.
# A YAML parse cannot tell you that `kubeletExtraArgs` became a list in v1beta4; kubeadm
# can, and does.
KUBEADM ?= kubeadm
SHELLCHECK ?= shellcheck
CONFIG_DIR := config
SCRIPTS := $(wildcard scripts/*.sh)
CONFIGS := $(wildcard $(CONFIG_DIR)/init-config.yaml $(CONFIG_DIR)/join-controlplane.yaml $(CONFIG_DIR)/join-worker.yaml)

.PHONY: validate validate-configs validate-shell validate-yaml validate-audit preflight init join-cp join-worker certs snapshot restore verify upgrade

validate: validate-configs validate-yaml validate-audit validate-shell ## everything, no cluster touched
	@echo "kubeadm: all checks passed"

validate-configs: ## kubeadm config validate - the real schema, not a YAML parse
	@echo "== kubeadm config validate ($(shell $(KUBEADM) version -o short 2>/dev/null || echo 'kubeadm not installed'))"
	@if ! command -v $(KUBEADM) >/dev/null 2>&1; then \
		echo "  skipped: kubeadm not installed (install the pinned version to run this gate)"; exit 1; fi
	@for f in $(CONFIGS); do printf '  %-34s ' "$$f"; $(KUBEADM) config validate --config "$$f" >/dev/null && echo ok; done

validate-yaml: ## every yaml here parses (configs, audit policy, ansible)
	@python3 -c "import glob,sys,yaml;bad=0
for f in glob.glob('**/*.yaml', recursive=True):
    try: list(yaml.safe_load_all(open(f)))
    except Exception as e: print('  FAIL',f,e); bad=1
sys.exit(bad)" && echo "  yaml: ok"

validate-audit: ## the audit policy must be a real audit.k8s.io/v1 Policy
	@python3 -c "import yaml,sys
d=yaml.safe_load(open('$(CONFIG_DIR)/audit-policy.yaml'))
assert d.get('apiVersion')=='audit.k8s.io/v1', d.get('apiVersion')
assert d.get('kind')=='Policy', d.get('kind')
rules=d.get('rules') or []
assert rules, 'no rules'
levels={r.get('level') for r in rules}
assert levels <= {'None','Metadata','Request','RequestResponse'}, levels
print('  audit: %d rules, levels %s' % (len(rules), sorted(levels)))"

validate-shell: ## bash -n + shellcheck on every script
	@for f in $(SCRIPTS); do bash -n "$$f" || exit 1; done; echo "  bash -n: ok"
	@if command -v $(SHELLCHECK) >/dev/null 2>&1; then \
		$(SHELLCHECK) -S warning $(SCRIPTS) && echo "  shellcheck: clean"; \
	else echo "  shellcheck not installed: syntax only"; fi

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

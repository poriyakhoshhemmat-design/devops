#!/usr/bin/env bash
# check-configs.sh — static sanity checks for the templates in this directory.
#
# This is not a Proxmox parser. It catches the failures that actually happen when
# editing these files by hand: a missing section, a copy-paste address that does
# not match corosync, a storage entry with no content type, a firewall that would
# drop your own access, an MTU that contradicts the bridge plan.
#
# Exits 1 if any check fails. No cluster, no root, no dependencies beyond bash+grep.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

pass=0
fail=0
ok()   { printf '  \033[32mok\033[0m   %s\n' "$*"; pass=$((pass + 1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; fail=$((fail + 1)); }
head_() { printf '\n\033[1m%s\033[0m\n' "$*"; }
has()  { grep -qE "$2" "$1"; }

head_ "files present"
for f in config/corosync.conf config/network/interfaces config/ceph/ceph.conf \
         config/ha/groups.cfg config/ha/resources.cfg config/firewall/cluster.fw \
         config/firewall/host.fw config/pbs/datastore.cfg config/pbs/prune.cfg \
         config/pbs/verify.cfg config/pbs/sync.cfg config/sdn/zones.cfg \
         config/sdn/vnets.cfg wireguard/configs/site-colo.conf \
         wireguard/configs/site-home.conf wireguard/configs/hub.conf \
         wireguard/configs/road-warrior.conf storage/config/storage.cfg; do
  if [ -f "$f" ]; then ok "$f"; else bad "$f missing"; fi
done

head_ "corosync: three nodes, two rings, protect the cluster"
c=config/corosync.conf
[ "$(grep -c 'ring0_addr' "$c")" -eq 3 ] && ok "3 ring0 addresses" || bad "expected 3 ring0_addr entries"
[ "$(grep -c 'ring1_addr' "$c")" -eq 3 ] && ok "3 ring1 addresses (redundant ring)" || bad "ring1 missing: single ring = single switch"
has "$c" 'provider: *corosync_votequorum' && ok "votequorum provider" || bad "quorum provider missing"
has "$c" 'config_version: *[0-9]+' && ok "config_version present" || bad "config_version missing"
has "$c" 'secauth: *on' && ok "secauth on" || bad "secauth off: cluster traffic unauthenticated"
[ "$(grep -c 'linknumber: *[01]' "$c")" -ge 2 ] && ok "two linknumber interfaces" || bad "needs two interface blocks"

head_ "network: bond order, MTU separation, VLAN-aware bridge"
i=config/network/interfaces
has "$i" 'bond-mode 802\.3ad' && ok "LACP bonding" || bad "bond-mode not 802.3ad"
has "$i" 'bond-lacp-rate fast' && ok "fast LACP convergence" || bad "lacp-rate fast missing"
has "$i" 'bridge-vlan-aware yes' && ok "vmbr0 is VLAN-aware" || bad "vmbr0 not VLAN-aware: guest tags will not work"
has "$i" 'bridge-vids 2-4094' && ok "full VLAN range allowed" || bad "bridge-vids too narrow"
# MTU plan: bond0/vmbr0 1500, bond1/vmbr1 9000
awk '/^auto bond0/,/^$/' "$i" | grep -q 'mtu 1500' && ok "bond0 MTU 1500 (guest/mgmt)" || bad "bond0 MTU not 1500"
awk '/^auto bond1/,/^$/' "$i" | grep -q 'mtu 9000' && ok "bond1 MTU 9000 (storage/ceph)" || bad "bond1 MTU not 9000"
awk '/^auto vmbr1$/,/^$/' "$i" | grep -q 'mtu 9000' && ok "vmbr1 MTU 9000 matches bond1" || bad "vmbr1 MTU mismatch (jumbo will blackhole)"
# no gateway on the storage bridge
# match an actual directive, not the word inside a comment
if awk '/^auto vmbr1$/,/^$/' "$i" | grep -qE '^[[:space:]]*gateway '; then
  bad "vmbr1 has a gateway: storage network must not be routed"
else ok "vmbr1 has no gateway (cluster-internal)"; fi

head_ "ceph: split networks, replicas, capacity rails"
ce=config/ceph/ceph.conf
has "$ce" 'public_network *= *10\.40\.30\.0/24' && ok "public network set" || bad "public_network missing"
has "$ce" 'cluster_network *= *10\.40\.31\.0/24' && ok "cluster network set (separate from public)" || bad "cluster_network missing"
has "$ce" 'osd_pool_default_size *= *3' && ok "3 replicas" || bad "replica count not 3"
has "$ce" 'osd_pool_default_min_size *= *2' && ok "min_size 2 (survives 1 OSD down)" || bad "min_size wrong: I/O blocks on a single OSD loss"
has "$ce" 'mon_osd_full_ratio' && ok "full ratio rail present" || bad "no full_ratio rail"

head_ "ha: groups restrictive, resources bounded"
g=config/ha/groups.cfg
[ "$(grep -c '^group:' "$g")" -ge 1 ] && ok "at least one HA group" || bad "no HA groups"
has "$g" 'restricted 1' && ok "restricted group (no wrong-node start)" || bad "groups not restricted"
has "$g" 'no-failback 1' && ok "no-failback set" || bad "no-failback missing: failover becomes two migrations"
r=config/ha/resources.cfg
[ "$(grep -c '^\s*state started' "$r")" -ge 1 ] && ok "HA resources declare state" || bad "no 'state started' resources"
if grep -qE '^\s*max_restart' "$r"; then ok "restart limits present"; else bad "no max_restart: crash-looping guest moves forever"; fi

head_ "firewall: cannot lock yourself out, corosync scoped"
cfw=config/firewall/cluster.fw
has "$cfw" 'enable: *1' && ok "datacenter firewall enabled" || bad "firewall not enabled"
has "$cfw" '\[IPSET management\]' && ok "management IPSet defined" || bad "no management IPSet"
has "$cfw" 'dport 8006' && ok "8006 allowed for management" || bad "no rule for the web UI/API: you will lock yourself out"
has "$cfw" 'dport 5405:5406' && ok "corosync ports scoped to cluster" || bad "corosync ports not scoped"
has config/firewall/host.fw 'group pve-core' && ok "host.fw uses pve-core group" || bad "host.fw does not apply pve-core"

head_ "pbs: datastore, retention, verify, one-way sync"
d=config/pbs/datastore.cfg
has "$d" 'path /mnt/datastore/' && ok "datastore path set" || bad "datastore path missing"
has "$d" 'gc-schedule' && ok "GC scheduled" || bad "no GC schedule: space never reclaimed"
has "$d" 'keep-monthly [0-9]+' && ok "monthly retention" || bad "no monthly retention"
has config/pbs/verify.cfg 'outdated-after [0-9]+' && ok "verify job with age limit" || bad "verify job missing"
s=config/pbs/sync.cfg
has "$s" 'remote ' && ok "sync has a remote" || bad "sync remote missing"
has "$s" 'rate [0-9]+' && ok "sync is bandwidth limited" || bad "no rate limit: sync will starve the tunnel"
has "$s" 'remove-vanished false' && ok "sync keeps vanished copies" || bad "remove-vanished true deletes the offsite copy"

head_ "storage.cfg: content types and shared flags"
st=storage/config/storage.cfg
if [ "$(grep -cE '^\s*content ' "$st")" -eq "$(grep -cE '^(dir|zfspool|rbd|nfs|pbs|lvmthin):' "$st")" ]; then
  ok "every storage declares a content type"
else bad "a storage entry has no content= line (PVE refuses to use it)"; fi
if grep -qE 'zfspool:.*' "$st" && awk '/^zfspool:/,/^$/' "$st" | grep -q 'shared 1'; then
  bad "local zfspool marked shared: migration will start a guest with an empty disk"
else ok "no local pool falsely marked shared"; fi
has "$st" 'krbd 0' && ok "ceph uses librbd (krbd off)" || bad "krbd setting missing (fine, but be deliberate)"

head_ "address plan consistency (docs vs configs)"
# pve1 must be 10.40.10.11 in interfaces and 10.40.10.11 in corosync ring0
if grep -q 'address 10\.40\.10\.11/24' "$i" && grep -q 'ring0_addr: 10\.40\.10\.11' "$c"; then
  ok "pve1 management address matches corosync ring0"
else bad "pve1 address in interfaces and corosync disagree"; fi
if grep -q 'address 10\.40\.20\.11/24' "$i" && grep -q 'ring1_addr: 10\.40\.20\.11' "$c"; then
  ok "pve1 corosync ring1 matches vmbr1.20"
else bad "ring1 address does not match the interfaces file"; fi
if grep -q 'address 10\.40\.30\.11/24' "$i" && grep -q 'public_network *= *10\.40\.30\.0/24' "$ce"; then
  ok "ceph public network matches the storage bridge"
else bad "ceph public network does not contain the node's vmbr1 address"; fi

head_ "leftover placeholders that must be replaced before use"
for ph in '<PBS_CERT_FINGERPRINT>' '<COLO_PRIVATE_KEY>' '<HOME_PRIVATE_KEY>' \
          '<COLO_PUBLIC_KEY>' '<HOME_PUBLIC_KEY>'; do
  if grep -rqF "$ph" config/ storage/config/ 2>/dev/null; then
    printf '  \033[33mnote\033[0m %s still a placeholder (expected in a template)\n' "$ph"
  fi
done

printf '\n%d checks passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1

#!/usr/bin/env python3
"""Cross-check the kubespray offline configuration against the Nexus it points at.

Three files define one contract, and nothing in kubespray or Nexus validates it:

  nexus/config/repos.groovy           the docker repository connector ports
  nexus/config/nginx-nexus.conf       the stream listeners in front of those ports
  kubespray/inventory/prod/group_vars/all/offline.yml   the ports the cluster dials

A typo in any one of them produces an install that works until the CNI or the sandbox
image step, then hangs on a connection refused 40 minutes in. This script makes that a
build failure instead.

It also checks the inventory invariants that matter in production: an odd etcd count,
a VIP inside the node subnet, and every host having an address.

Exit 1 on any finding.
"""
import os
import re
import sys

import yaml

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
NEXUS = os.path.join(REPO, "nexus")

failures = []
notes = []


def read(path):
    try:
        return open(path, encoding="utf-8").read()
    except OSError as exc:
        failures.append(f"cannot read {os.path.relpath(path, REPO)}: {exc}")
        return ""


def nexus_ports():
    """Port per docker repository, from repos.groovy."""
    groovy = read(os.path.join(NEXUS, "config", "repos.groovy"))
    ports = {}
    # loop entries: [name: 'docker-k8s', port: 5001, remote: ...]
    for m in re.finditer(r"name:\s*'([^']+)',\s*port:\s*(\d+)", groovy):
        ports[m.group(1)] = int(m.group(2))
    # createDockerHosted('docker-hosted', 5000, ...)
    m = re.search(r"createDockerHosted\('docker-hosted',\s*(\d+)", groovy)
    if m:
        ports["docker-hosted"] = int(m.group(1))
    # createDockerProxy('docker-proxy', 'https://registry-1.docker.io', 'HUB', 5005, ...)
    m = re.search(r"createDockerProxy\('docker-proxy',\s*'[^']+',\s*'[^']*',\s*(\d+)", groovy)
    if m:
        ports["docker-proxy"] = int(m.group(1))
    return ports


def nginx_listeners():
    conf = read(os.path.join(NEXUS, "config", "nginx-nexus.conf"))
    # only the stream block has bare `listen <port>;`
    stream = conf.split("stream {", 1)[-1]
    return {int(p) for p in re.findall(r"^\s*listen\s+(\d+);", stream, re.M)}


def offline_vars():
    path = os.path.join(HERE, "inventory", "prod", "group_vars", "all", "offline.yml")
    doc = yaml.safe_load(read(path)) or {}
    # The vars use {{ registry_host }}:PORT; resolve to the port number.
    resolved = {}
    for key, value in doc.items():
        if not isinstance(value, str):
            continue
        m = re.search(r":(\d{2,5})\s*$", value.strip())
        if m:
            resolved[key] = int(m.group(1))
    return doc, resolved


def check_port_contract():
    ports = nexus_ports()
    listeners = nginx_listeners()
    doc, resolved = offline_vars()

    if not ports:
        failures.append("repos.groovy: no docker repository ports found")
        return
    if not listeners:
        failures.append("nginx-nexus.conf: no stream listeners found")
        return

    # 1. every repo port has a listener
    for repo, port in ports.items():
        if port not in listeners:
            failures.append(f"{repo} binds :{port} but nginx has no 'listen {port}' in the stream block - "
                            f"the cluster would get connection refused")

    # 2. every port offline.yml dials exists as a listener
    for var, port in resolved.items():
        if not var.endswith("_image_repo"):
            continue
        if port not in listeners:
            failures.append(f"offline.yml: {var} -> :{port} has no nginx stream listener")

    # 3. the variable -> repository mapping is the one intended
    expected = {
        "kube_image_repo": "docker-k8s",
        "quay_image_repo": "docker-quay",
        "github_image_repo": "docker-ghcr",
        "gcr_image_repo": "docker-gcr",
        "docker_image_repo": "docker-proxy",
    }
    for var, repo in expected.items():
        port = resolved.get(var)
        if port is None:
            failures.append(f"offline.yml: {var} is missing (kubespray would fall back to upstream)")
            continue
        if ports.get(repo) != port:
            failures.append(f"offline.yml: {var} -> :{port} but {repo} is on :{ports.get(repo)}")

    if "files_repo" not in doc:
        failures.append("offline.yml: files_repo missing - binaries would come from upstream")
    elif not str(doc["files_repo"]).startswith("https://"):
        failures.append("offline.yml: files_repo should be https (it carries kubelet binaries)")

    # containerd talks to the mirrors directly: they must be http, matching nginx's plain
    # stream listener (no TLS termination on the registry ports here).
    for mirror in doc.get("containerd_registries_mirrors") or []:
        for m in mirror.get("mirrors") or []:
            if not str(m.get("host", "")).startswith("http://"):
                failures.append(f"offline.yml: containerd mirror {m.get('host')} is not http:// - "
                                f"nginx does not terminate TLS on the registry ports")

    notes.append(f"port contract: {len(ports)} nexus repos, {len(listeners)} nginx listeners, "
                 f"{len(resolved)} offline.yml vars")


def check_inventory():
    path = os.path.join(HERE, "inventory", "prod", "hosts.yaml")
    inv = yaml.safe_load(read(path)) or {}
    all_hosts = (inv.get("all") or {}).get("hosts") or {}
    children = (inv.get("all") or {}).get("children") or {}

    if not all_hosts:
        failures.append("hosts.yaml: no hosts")
        return
    for name, host in all_hosts.items():
        if not (host or {}).get("ansible_host"):
            failures.append(f"hosts.yaml: {name} has no ansible_host")

    def group(name):
        return ((children.get(name) or {}).get("hosts") or {})

    etcd = group("etcd")
    control = group("kube_control_plane")
    workers = group("kube_node")

    if not etcd:
        failures.append("hosts.yaml: no etcd group")
    elif len(etcd) % 2 == 0:
        failures.append(f"hosts.yaml: {len(etcd)} etcd members is even - quorum needs an odd number")
    if len(control) == 0:
        failures.append("hosts.yaml: no kube_control_plane group")
    # Stacked etcd means the two groups are the same set; a mismatch is usually a typo.
    if etcd and control and set(etcd) != set(control):
        failures.append("hosts.yaml: etcd and kube_control_plane differ - "
                        "(stacked etcd expected here; a dedicated etcd group needs its own sizing)")

    all_vars = yaml.safe_load(read(os.path.join(HERE, "inventory", "prod", "group_vars", "all", "all.yml"))) or {}
    vip = str(all_vars.get("kube_vip_address", ""))
    if not vip:
        failures.append("all.yml: kube_vip_address missing - the kubeconfig would point at one node")
    else:
        # The VIP must sit in the node subnet, or it is unreachable from the nodes.
        node_ips = [str(h.get("ip", "")) for h in all_hosts.values() if h]
        if node_ips and node_ips[0]:
            subnet = ".".join(node_ips[0].split(".")[:3])
            if not vip.startswith(subnet + "."):
                failures.append(f"all.yml: kube_vip_address {vip} is outside the node subnet {subnet}.0/24")

    if all_vars.get("offline") is not True:
        failures.append("all.yml: offline is not true - kubespray would fetch from the internet")
    if all_vars.get("enable_nodelocaldns") and not all_vars.get("nodelocaldns_ip"):
        failures.append("all.yml: nodelocaldns enabled without nodelocaldns_ip")

    notes.append(f"inventory: {len(all_hosts)} hosts, {len(control)} control plane, "
                 f"{len(workers)} workers, {len(etcd)} etcd")


def main():
    check_port_contract()
    check_inventory()

    # kubespray version + kube_version sanity
    k8s = yaml.safe_load(read(os.path.join(HERE, "inventory", "prod", "group_vars",
                                           "k8s_cluster", "k8s-cluster.yml"))) or {}
    version = str(k8s.get("kube_version", ""))
    if not re.match(r"^v1\.\d+\.\d+$", version):
        failures.append(f"k8s-cluster.yml: kube_version {version!r} is not a pinned patch version")
    notes.append(f"kube_version: {version}")

    for n in notes:
        print(f"  note {n}")
    if failures:
        for f in failures:
            print(f"  FAIL {f}", file=sys.stderr)
        return 1
    print("  ok   offline contract holds: nexus repos, nginx listeners and offline.yml agree")
    return 0


if __name__ == "__main__":
    sys.exit(main())

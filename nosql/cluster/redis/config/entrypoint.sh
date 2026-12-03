#!/bin/sh
# Entrypoint for the Redis data nodes: one image, one config file, two roles.
#
# Why not two static configs: a primary config and a replica config drift, and drift between
# them is how a failover produces a node that starts but cannot serve (missing masterauth,
# missing replicaof, different maxmemory). Injecting the role at start makes drift impossible.
#
# Why not `--replicaof host port` on the command line: Sentinel REWRITES the running config
# when it promotes a node. A command-line override cannot be rewritten, so the node comes back
# as a replica of a host that is now a replica - a loop, and no writes anywhere.
set -eu

: "${REDIS_PASSWORD:?REDIS_PASSWORD must be set}"
: "${REDIS_ROLE:=primary}"

COPY=/tmp/redis.conf
cp /usr/local/etc/redis/redis.conf "$COPY"

# A node needs its password to serve clients, and masterauth to sync from its master.
{
  printf '\n# --- injected at start by entrypoint.sh ---\n'
  printf 'requirepass %s\n' "$REDIS_PASSWORD"
  printf 'masterauth %s\n' "$REDIS_PASSWORD"
} >> "$COPY"

if [ "$REDIS_ROLE" = "replica" ]; then
  : "${REDIS_PRIMARY_HOST:?REDIS_PRIMARY_HOST must be set for REDIS_ROLE=replica}"
  printf 'replicaof %s 6379\n' "$REDIS_PRIMARY_HOST" >> "$COPY"
fi

# The config must be writable by Redis itself: Sentinel appends `replicaof`/`masterauth` lines
# and rewrites the file on failover. A read-only mount is the classic "failover happened but
# the replicas still point at the old master".
chown redis:redis "$COPY" 2>/dev/null || true

exec redis-server "$COPY"

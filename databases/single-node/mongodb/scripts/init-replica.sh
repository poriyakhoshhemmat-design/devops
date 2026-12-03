#!/usr/bin/env bash
# Initiate the one-member replica set and create the first user.
#
#   ./init-replica.sh [--user admin --password <from .env>] [--host localhost:27017]
#
# Run ONCE, after `docker compose up -d` and after mongod is healthy. It is idempotent: if the
# set is already initiated it only verifies.
#
# Why this cannot be left to the image's MONGO_INITDB_ROOT_USERNAME: the localhost exception
# is the only window in which a user can be created without credentials, and it closes as
# soon as one exists. Doing it explicitly, once, means the credentials are in .env (gitignored)
# rather than in the compose file's environment where `docker inspect` shows them to anyone.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOST="${MONGO_HOST:-localhost:27017}"
ADMIN_USER="${MONGO_ADMIN_USER:-admin}"

while [ $# -gt 0 ]; do
  case "$1" in
    --host) HOST="$2"; shift 2 ;;
    --user) ADMIN_USER="$2"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

ENV_FILE="$ROOT/.env"
if [ -f "$ENV_FILE" ]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi
: "${MONGO_ADMIN_PASSWORD:?MONGO_ADMIN_PASSWORD is not set (see .env.example)}"

# The keyfile must exist before mongod starts; compose mounts it read-only. Generate it once
# per deployment: a shared keyfile is a shared cluster, and rotating it is a rolling restart.
KEYFILE="$ROOT/config/keyfile"
if [ ! -s "$KEYFILE" ]; then
  printf '== generating keyfile (0640, 22 chars per member as MongoDB requires)\n'
  # openssl rand -base64 756 is the documented size: 756 bytes of base64, no whitespace, and
  # all members must hold the identical file.
  ( umask 077; openssl rand -base64 756 > "$KEYFILE" )
  chmod 0400 "$KEYFILE"
  printf '  created %s - copy it to every member of the set, and to your secret store\n' "$KEYFILE"
fi

printf '== waiting for mongod at %s\n' "$HOST"
for _ in $(seq 1 60); do
  if mongosh "mongodb://${HOST}/admin?directConnection=true" --quiet --eval 'db.adminCommand({ping:1}).ok' >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

printf '== initiating replica set rs0 (single member)\n'
mongosh "mongodb://${HOST}/admin?directConnection=true" --quiet --eval '
  try {
    const s = rs.status();
    print("already initiated: " + s.set + " with " + s.members.length + " member(s)");
  } catch (e) {
    if (e.codeName === "NotYetInitialized" || e.code === 94) {
      rs.initiate({
        _id: "rs0",
        members: [{ _id: 0, host: "'"${MONGO_RS_HOST:-localhost:27017}"'" }]
      });
      print("initiated rs0");
    } else {
      throw e;
    }
  }
'

printf '== waiting for PRIMARY\n'
for _ in $(seq 1 60); do
  if mongosh "mongodb://${HOST}/admin?directConnection=true" --quiet --eval 'db.hello().isWritablePrimary' 2>/dev/null | grep -q true; then
    printf '  ok primary elected\n'; break
  fi
  sleep 2
done

printf '== creating the admin user (this closes the localhost exception)\n'
mongosh "mongodb://${HOST}/admin?directConnection=true" --quiet --eval "
  if (db.getUser('${ADMIN_USER}') === null) {
    db.createUser({ user: '${ADMIN_USER}', pwd: '${MONGO_ADMIN_PASSWORD}',
      roles: [{ role: 'root', db: 'admin' }] });
    print('created user ${ADMIN_USER}');
  } else {
    print('user ${ADMIN_USER} already exists');
  }
"

printf '== verification (authenticated)\n'
mongosh "mongodb://${ADMIN_USER}:${MONGO_ADMIN_PASSWORD}@${HOST}/admin?authSource=admin" --quiet --eval '
  const s = rs.status();
  print("set: " + s.set + ", members: " + s.members.map(m => m.name + "=" + m.stateStr).join(", "));
  print("oplog window (h): " + ((db.getSiblingDB("local").oplog.rs.stats().maxSize) / 1073741824));
'

printf '\nnext: turn on authentication in the application connection string with\n'
printf '  authSource=admin&replicaSet=rs0&retryWrites=true&w=majority\n'

#!/usr/bin/env bash
# Initiate the three-member replica set and create the first user.
#
#   ./init-replica.sh [--hosts "mongo-1:27017,mongo-2:27017,mongo-3:27017"]
#
# Idempotent: an already-initiated set is verified, not re-initiated (`rs.initiate` on a live
# set throws, and a script that half-runs is worse than one that refuses).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOSTS="${MONGO_RS_HOSTS:-mongo-1:27017,mongo-2:27017,mongo-3:27017}"
ADMIN_USER="${MONGO_ADMIN_USER:-admin}"

while [ $# -gt 0 ]; do
  case "$1" in
    --hosts) HOSTS="$2"; shift 2 ;;
    -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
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
: "${MONGO_ADMIN_PASSWORD:?MONGO_ADMIN_PASSWORD is not set}"

# One keyfile, identical on all three members. It is the internal auth secret: with it, members
# accept each other; without it, `rs.add` fails with `unauthorized`.
KEYFILE="$ROOT/config/keyfile"
if [ ! -s "$KEYFILE" ]; then
  printf '== generating keyfile\n'
  ( umask 077; openssl rand -base64 756 > "$KEYFILE" )
  chmod 0400 "$KEYFILE"
  printf '  created %s - it must be byte-identical on every member, and stored in your secret store\n' "$KEYFILE"
  printf '  restart the members if they started before it existed: docker compose restart\n'
fi

# Build the member document list from the host list, in order: the first host is the seed.
MEMBERS=""
IFS=',' read -r -a host_arr <<< "$HOSTS"
for i in "${!host_arr[@]}"; do
  host="$(printf '%s' "${host_arr[$i]}" | tr -d ' ')"
  # Priorities: 2/1/1 makes the election prefer mongo-1 after a failure, which keeps writes on
  # one host until it is genuinely gone. Priority 0 would make a member unelectable - the right
  # setting for a DR member in another site, wrong here.
  prio=$(( i == 0 ? 2 : 1 ))
  MEMBERS="${MEMBERS}{ _id: ${i}, host: \"${host}\", priority: ${prio} },"
done
MEMBERS="${MEMBERS%,}"

printf '== waiting for members to accept connections\n'
for host in "${host_arr[@]}"; do
  h="$(printf '%s' "$host" | tr -d ' ')"
  name="${h%%:*}"
  for _ in $(seq 1 30); do
    if docker compose -f "$ROOT/docker-compose.yml" exec -T "$name" mongosh --quiet --eval 'db.adminCommand({ping:1}).ok' >/dev/null 2>&1; then
      printf '  ok %s\n' "$name"; break
    fi
    sleep 2
  done
done

printf '== initiating rs0 with %s\n' "$HOSTS"
docker compose -f "$ROOT/docker-compose.yml" exec -T mongo-1 mongosh --quiet --eval "
  try {
    const s = rs.status();
    print('already initiated: ' + s.set + ' (' + s.members.length + ' members)');
  } catch (e) {
    if (e.codeName === 'NotYetInitialized' || e.code === 94) {
      const r = rs.initiate({ _id: 'rs0', members: [ ${MEMBERS} ] });
      print('initiated: ' + JSON.stringify(r));
    } else { throw e; }
  }
"

printf '== waiting for a PRIMARY\n'
for _ in $(seq 1 90); do
  if docker compose -f "$ROOT/docker-compose.yml" exec -T mongo-1 mongosh --quiet \
       --eval 'db.hello().isWritablePrimary' 2>/dev/null | grep -q true; then
    printf '  ok\n'; break
  fi
  sleep 2
done

printf '== creating the admin user (closes the localhost exception)\n'
docker compose -f "$ROOT/docker-compose.yml" exec -T mongo-1 mongosh --quiet --eval "
  if (db.getUser('${ADMIN_USER}') === null) {
    db.createUser({ user: '${ADMIN_USER}', pwd: '${MONGO_ADMIN_PASSWORD}',
      roles: [{ role: 'root', db: 'admin' }] });
    print('created ${ADMIN_USER}');
  } else { print('${ADMIN_USER} exists'); }
"

printf '== member state\n'
docker compose -f "$ROOT/docker-compose.yml" exec -T mongo-1 mongosh \
  -u "$ADMIN_USER" -p "$MONGO_ADMIN_PASSWORD" --authenticationDatabase admin --quiet \
  --eval 'rs.status().members.forEach(m => print("  " + m.name + " " + m.stateStr + " health=" + m.health))'

printf '\nConnection string for the application:\n'
printf '  mongodb://%s:<password>@%s/admin?replicaSet=rs0&authSource=admin&retryWrites=true&w=majority\n' \
  "$ADMIN_USER" "$HOSTS"

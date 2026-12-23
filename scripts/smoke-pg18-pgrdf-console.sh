#!/usr/bin/env bash
# smoke-pg18-pgrdf-console.sh — the gate for bundle-pg18-pgrdf-console.
#
#   bash scripts/smoke-pg18-pgrdf-console.sh [image]     default: ociger-pg18-pgrdf-console:local
#
# What it proves about the image, in the order an adopter meets it:
#   a plain `docker run` comes up with the console connected to the database as
#   its own read-only role; data loaded through psql shows in the console and
#   answers over /mcp; nothing the console can reach is able to write; and the
#   database is closed to the network until the operator supplies a password.
#
# Every check reads the RUNNING container. Versions are compared with
# versions.yaml (via lib/versions.sh), never with a literal kept here.
#
# Optional: OCIGER_PGRDF_CONSOLE_REF=<image ref> — the console image the bundle
# was built from. When set, the console binary inside the bundle is compared
# byte for byte with the one in that image (same architecture as this host).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/versions.sh
source "$ROOT/scripts/lib/versions.sh"

IMAGE="${1:-ociger-pg18-pgrdf-console:local}"
OWN="pg18-pgrdf-console-smoke"
NET="ociger-pg18-pgrdf-console-net"
C1="ociger-pg18-pgrdf-console-smoke"      # the default posture, no settings at all
C2="ociger-pg18-pgrdf-console-smoke-b"    # a password supplied, /mcp started off
C3="ociger-pg18-pgrdf-console-smoke-c"    # a bad setting, which must stop the boot
P1="${SMOKE_CONSOLE_PORT:-53313}"
P2="${SMOKE_CONSOLE_PORT_B:-53314}"
ROLE="pgrdf_mcp__pgrdf"
GRAPH="http://example.org/smoke/people"
PASSWORD="smoke-$(date +%s)-pw"

EXPECTED_PGRDF="${PGRDF_EXPECTED_VERSION:-$OCIGER_PG18_PGRDF_CONSOLE_PGRDF_VERSION}"
EXPECTED_SERVER="${POSTGRES_EXPECTED_SERVER_VERSION:-$OCIGER_POSTGRES_SERVER_VERSION}"
EXPECTED_CONSOLE="${PGRDF_CONSOLE_EXPECTED_VERSION:-$OCIGER_PGRDF_CONSOLE_VERSION}"

n=0
ok()   { n=$((n + 1)); printf '  ✓ %s\n' "$1"; }
step() { printf '\n── %s\n' "$1"; }
die() {
  printf '\n  ✗ %s\n' "$1" >&2
  for c in "$C1" "$C2" "$C3"; do
    if docker inspect "$c" >/dev/null 2>&1; then
      printf '\n  ── last log lines of %s\n' "$c" >&2
      docker logs "$c" 2>&1 | tail -25 | sed 's/^/    /' >&2
    fi
  done
  exit 1
}

# Only what this script created is ever removed: both carry its label.
label_of() { docker inspect -f '{{ index .Config.Labels "io.sporaxis.ociger" }}' "$1" 2>/dev/null || true; }
remove_owned() {
  local c
  for c in "$C1" "$C2" "$C3"; do
    if docker inspect "$c" >/dev/null 2>&1; then
      [ "$(label_of "$c")" = "$OWN" ] || { echo "refusing to remove container '$c': not created by this smoke" >&2; exit 1; }
      docker rm -f -v "$c" >/dev/null
    fi
  done
  if docker network inspect "$NET" >/dev/null 2>&1; then
    local l
    l="$(docker network inspect -f '{{ index .Labels "io.sporaxis.ociger" }}' "$NET" 2>/dev/null || true)"
    [ "$l" = "$OWN" ] || { echo "refusing to remove network '$NET': not created by this smoke" >&2; exit 1; }
    docker network rm "$NET" >/dev/null
  fi
}
trap 'remove_owned' EXIT

# json <python expression over d>   — reads one JSON document on stdin.
json() { python3 -c 'import sys, json
d = json.load(sys.stdin)
v = eval(sys.argv[1])
print(json.dumps(v) if isinstance(v, (dict, list)) else ("" if v is None else str(v).lower() if isinstance(v, bool) else v))' "$1"; }

api()  { curl -sS -m 10 "http://localhost:$1$2"; }
mcp()  { curl -sS -m 20 -X POST "http://localhost:$1/mcp" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d "$2"; }
http() { curl -sS -m 10 -o /dev/null -w '%{http_code}' "$@"; }
psql_in() { local c="$1"; shift; docker exec "$c" psql -v ON_ERROR_STOP=1 -tA "$@"; }
# A PostgreSQL client that is NOT inside the server's container: the image's
# own psql, started on the same docker network. It reaches the server the way
# anything outside the container does, through the network.
psql_remote() { local host="$1" pw="$2"; shift 2; docker run --rm --network "$NET" -e PGPASSWORD="$pw" --entrypoint /usr/lib/postgresql/18/bin/psql "$IMAGE" -h "$host" -d postgres -w -v ON_ERROR_STOP=1 -tA "$@"; }

wait_for_door() {
  local port="$1" out
  for _ in $(seq 1 90); do
    out="$(curl -s -m 3 "http://localhost:$port/api/door" || true)"
    case "$out" in *'"outcome":"result"'*) return 0 ;; esac
    sleep 1
  done
  return 1
}

echo "smoke: $IMAGE"
echo "expecting: PostgreSQL $EXPECTED_SERVER · pgRDF $EXPECTED_PGRDF · console $EXPECTED_CONSOLE"
[ -n "$EXPECTED_PGRDF" ] && [ -n "$EXPECTED_SERVER" ] && [ -n "$EXPECTED_CONSOLE" ] || die "versions.yaml did not yield all three expected versions"

remove_owned
docker network create --label "io.sporaxis.ociger=$OWN" "$NET" >/dev/null

# ─────────────────────────────────────────────────────────────────────────────
step "① a plain docker run: no settings, no volume, one published port"
docker run -d --name "$C1" --label "io.sporaxis.ociger=$OWN" --network "$NET" -p "127.0.0.1:$P1:3303" "$IMAGE" >/dev/null
wait_for_door "$P1" || die "the console did not report a connected database within 90 s (GET /api/door never said outcome result)"
ok "console answers and its door reports a result"

# ─────────────────────────────────────────────────────────────────────────────
step "② the database: PostgreSQL and pgRDF at the pinned versions, pgRDF preloaded"
got="$(psql_in "$C1" -c 'SHOW server_version' | head -1)"
case "$got" in "$EXPECTED_SERVER"|"$EXPECTED_SERVER "*) ok "server_version $got" ;; *) die "server_version is '$got', versions.yaml pins $EXPECTED_SERVER" ;; esac
got="$(psql_in "$C1" -c "SELECT extversion FROM pg_extension WHERE extname='pgrdf'")"
[ "$got" = "$EXPECTED_PGRDF" ] || die "pgrdf extversion is '$got', versions.yaml pins $EXPECTED_PGRDF"
got="$(psql_in "$C1" -c 'SELECT pgrdf.version()')"
[ "$got" = "$EXPECTED_PGRDF" ] || die "pgrdf.version() is '$got', versions.yaml pins $EXPECTED_PGRDF"
got="$(psql_in "$C1" -c 'SELECT pgrdf.build_id()')"
[ "$got" = "v$EXPECTED_PGRDF" ] || die "pgrdf.build_id() is '$got', expected v$EXPECTED_PGRDF"
ok "pgRDF $EXPECTED_PGRDF: extension, library and build id agree"
got="$(psql_in "$C1" -c "SELECT pgrdf.stats()->>'shmem_ready'")"
[ "$got" = "true" ] || die "pgRDF is installed but not preloaded (shmem_ready=$got)"
ok "pgRDF is preloaded (shmem_ready)"

# ─────────────────────────────────────────────────────────────────────────────
step "③ the console: its version, the role it holds, the floor it needs"
door="$(api "$P1" /api/door)"
got="$(printf '%s' "$door" | json "d['data']['core']['version']")"
[ "$got" = "$EXPECTED_CONSOLE" ] || die "the running console reports version '$got', versions.yaml pins $EXPECTED_CONSOLE"
got="$(docker run --rm --entrypoint /usr/local/bin/pgrdf-console "$IMAGE" --version)"
[ "$got" = "pgrdf-web-console $EXPECTED_CONSOLE" ] || die "--version prints '$got', expected 'pgrdf-web-console $EXPECTED_CONSOLE'"
ok "console $EXPECTED_CONSOLE (the running server and --version agree with the pin)"
[ "$(printf '%s' "$door" | json "d['data']['role']['connected_as']")" = "$ROLE" ] || die "the console is not connected as $ROLE: $door"
[ "$(printf '%s' "$door" | json "d['data']['role']['verdict']")" = "confirmed" ] || die "the console did not confirm its role: $door"
ok "connected as $ROLE, confirmed"
[ "$(printf '%s' "$door" | json "d['data']['engine']['version']")" = "$EXPECTED_PGRDF" ] || die "the console sees another pgRDF than the pin: $door"
[ "$(printf '%s' "$door" | json "d['data']['engine']['citable']")" = "true" ] || die "the console reports the engine's three version planes disagree: $door"
[ "$(printf '%s' "$door" | json "d['data']['floor']['met']")" = "true" ] || die "the console's pgRDF floor is not met: $door"
ok "the console's pgRDF floor ($(printf '%s' "$door" | json "d['data']['floor']['required']")) is met by $EXPECTED_PGRDF"
[ "$(printf '%s' "$door" | json "d['data']['posture']")" = "read-only" ] || die "the default posture is not read-only: $door"
ok "posture read-only"
if [ -n "${OCIGER_PGRDF_CONSOLE_REF:-}" ]; then
  tmp="$(mktemp -d)"
  cid="$(docker create "$OCIGER_PGRDF_CONSOLE_REF")"; docker cp "$cid:/pgrdf-console" "$tmp/upstream" >/dev/null; docker rm "$cid" >/dev/null
  docker cp "$C1:/usr/local/bin/pgrdf-console" "$tmp/bundled" >/dev/null
  a="$(shasum -a 256 "$tmp/upstream" | awk '{print $1}')"; b="$(shasum -a 256 "$tmp/bundled" | awk '{print $1}')"
  rm -rf "$tmp"
  [ "$a" = "$b" ] || die "the console binary in the bundle ($b) is not the one in $OCIGER_PGRDF_CONSOLE_REF ($a)"
  ok "console binary is byte for byte the one in $OCIGER_PGRDF_CONSOLE_REF"
fi

# ─────────────────────────────────────────────────────────────────────────────
step "④ data loaded through psql is what the console and /mcp read"
psql_in "$C1" -c "SELECT pgrdf.add_graph('$GRAPH')" >/dev/null
got="$(docker exec -i "$C1" psql -v ON_ERROR_STOP=1 -tA <<SQL
SELECT pgrdf.parse_turtle(\$\$
@prefix ex:   <http://example.org/> .
@prefix foaf: <http://xmlns.com/foaf/0.1/> .
ex:alice a ex:Engineer ; foaf:name "Alice" ; foaf:knows ex:bob .
ex:bob   a ex:Manager  ; foaf:name "Bob" .
\$\$, pgrdf.graph_id('$GRAPH'));
SQL
)"
[ "$got" = "5" ] || die "loading the sample graph read '$got' triples, expected 5"
ok "5 triples loaded as the superuser, through the image's own psql"
graphs="$(api "$P1" /api/graphs)"
[ "$(printf '%s' "$graphs" | json "d['outcome']")" = "result" ] || die "GET /api/graphs: $graphs"
[ "$(printf '%s' "$graphs" | json "d['data']['totals']['scope']")" = "all" ] || die "the console lists only its own graphs, not every graph: $graphs"
got="$(printf '%s' "$graphs" | json "[g['asserted'] for g in d['data']['graphs'] if g['iri'] == '$GRAPH']")"
[ "$got" = "[5]" ] || die "the console does not list <$GRAPH> with 5 triples (got $got)"
ok "the console lists a graph another role loaded, with its 5 triples"
status="$(mcp "$P1" '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"pgrdf_status","arguments":{}}}')"
[ "$(printf '%s' "$status" | json "d['result'].get('isError', False)")" = "false" ] || die "/mcp pgrdf_status: $status"
text="$(printf '%s' "$status" | json "d['result']['content'][0]['text']")"
case "$text" in *"pgRDF $EXPECTED_PGRDF"*"server $EXPECTED_CONSOLE"*) ;; *) die "/mcp pgrdf_status does not report pgRDF $EXPECTED_PGRDF and server $EXPECTED_CONSOLE: $text" ;; esac
case "$text" in *"$ROLE · confirmed · posture read-only"*) ;; *) die "/mcp pgrdf_status does not confirm the role and posture: $text" ;; esac
case "$text" in *"temp          guarded"*) ;; *) die "/mcp pgrdf_status reports the temp-file guard missing: $text" ;; esac
ok "/mcp answers from the database (status: role confirmed, read-only, temp guarded)"
q="$(mcp "$P1" "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"pgrdf_query\",\"arguments\":{\"query\":\"SELECT (COUNT(*) AS ?n) WHERE { GRAPH <$GRAPH> { ?s ?p ?o } }\"}}}")"
text="$(printf '%s' "$q" | json "d['result']['content'][0]['text']")"
case "$text" in *'{"n":"5"}'*) ok "/mcp pgrdf_query counts the 5 triples" ;; *) die "/mcp pgrdf_query did not count 5 triples: $text" ;; esac
got="$(mcp "$P1" '{"jsonrpc":"2.0","id":3,"method":"tools/list"}' | json "len(d['result']['tools'])")"
[ "$got" -ge 1 ] || die "/mcp lists no tools"
ok "/mcp lists $got tools"

# ─────────────────────────────────────────────────────────────────────────────
step "⑤ nothing the console can reach is able to write"
# The controlled test: each of these would SUCCEED if the role had been granted
# more than it should. They must fail, and the graph must not exist afterwards.
w="$(mcp "$P1" '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"pgrdf_graph_create","arguments":{"iri":"urn:smoke:must-not-exist"}}}')"
# Judged by the result's error flag and by what is in the database afterwards
# (below), never by the wording of the refusal, which is the console's to change.
[ "$(printf '%s' "$w" | json "d['result'].get('isError', False)")" = "true" ] || die "a write tool over /mcp was NOT refused: $w"
ok "a write tool over /mcp is refused (the result is an error)"
if out="$(psql_in "$C1" -U "$ROLE" -c "SELECT pgrdf.add_graph('urn:smoke:must-not-exist')" 2>&1)"; then die "the console's role created a graph in SQL: $out"; fi
ok "PostgreSQL refuses pgrdf.add_graph() to $ROLE"
if out="$(psql_in "$C1" -U "$ROLE" -c "INSERT INTO pgrdf._pgrdf_graphs DEFAULT VALUES" 2>&1)"; then die "the console's role inserted into a pgRDF table: $out"; fi
case "$out" in *"permission denied"*) ok "PostgreSQL refuses a direct INSERT into a pgRDF table to $ROLE" ;; *) die "the direct INSERT failed for another reason than permission: $out" ;; esac
got="$(psql_in "$C1" -c "SELECT count(*) FROM pgrdf.graph_inventory() WHERE iri = 'urn:smoke:must-not-exist'")"
[ "$got" = "0" ] || die "a refused write left a graph behind"
got="$(psql_in "$C1" -c "SELECT rolsuper::int + rolcreatedb::int + rolcreaterole::int + rolreplication::int + rolbypassrls::int FROM pg_roles WHERE rolname = '$ROLE'")"
[ "$got" = "0" ] || die "$ROLE holds a role attribute it must not (super/createdb/createrole/replication/bypassrls)"
got="$(psql_in "$C1" -c "SELECT (rolpassword IS NULL)::int FROM pg_authid WHERE rolname = '$ROLE'")"
[ "$got" = "1" ] || die "$ROLE has a password; none may be set by the image"
ok "$ROLE: no superuser, createdb, createrole, replication or bypassrls; no password"

# ─────────────────────────────────────────────────────────────────────────────
step "⑥ who runs what"
# `docker top` needs the pid column in what it asks ps for.
top="$(docker top "$C1" -eo pid,uid,args)" || die "docker top failed"
printf '%s\n' "$top" | awk '$3 ~ /pgrdf-console$/ { found = 1; if ($2 != 65532) bad = 1 } END { exit (found && !bad) ? 0 : 1 }' || die "the console does not run as uid 65532: $top"
printf '%s\n' "$top" | awk '$3 ~ /bin\/postgres$/ { found = 1; if ($2 != 999) bad = 1 } END { exit (found && !bad) ? 0 : 1 }' || die "PostgreSQL does not run as uid 999: $top"
printf '%s\n' "$top" | awk 'NR > 1 && $2 == 0 && $3 !~ /ociger-supervisor$/ { bad = 1 } END { exit bad ? 1 : 0 }' || die "a process other than the supervisor runs as root: $top"
ok "console runs as uid 65532, PostgreSQL as uid 999 (only the supervisor, which listens on nothing, is root)"
docker exec "$C1" /usr/local/bin/pgrdf-console --health || die "the image's own HEALTHCHECK command failed"
ok "the HEALTHCHECK command passes"
[ "$(http -H 'Host: not-this-machine.example' "http://localhost:$P1/api/door")" = "403" ] || die "the console answered a request for a host name it was not told about"
ok "a request naming another host is refused (403)"

# ─────────────────────────────────────────────────────────────────────────────
step "⑦ the database is closed to the network until a password is supplied"
if out="$(psql_remote "$C1" "" -U postgres -c 'SELECT 1' 2>&1)"; then die "postgres logged in over the network with no password: $out"; fi
case "$out" in *"no password supplied"*|*"password authentication failed"*) ok "postgres over the network, no password: refused" ;; *) die "the network login failed for an unexpected reason: $out" ;; esac
if out="$(psql_remote "$C1" "anything" -U postgres -c 'SELECT 1' 2>&1)"; then die "postgres logged in over the network with a guessed password: $out"; fi
ok "postgres over the network, a guessed password: refused (the role has none)"
if out="$(psql_remote "$C1" "" -U "$ROLE" -c 'SELECT 1' 2>&1)"; then die "$ROLE logged in over the network with no password: $out"; fi
ok "$ROLE over the network: refused"

docker run -d --name "$C2" --label "io.sporaxis.ociger=$OWN" --network "$NET" -p "127.0.0.1:$P2:3303" \
  -e OCIGER_POSTGRES_PASSWORD="$PASSWORD" -e CONSOLE_MCP=off "$IMAGE" >/dev/null
wait_for_door "$P2" || die "the second container (password supplied, /mcp off) did not come up"
got="$(psql_remote "$C2" "$PASSWORD" -U postgres -c 'SELECT current_user')" || die "postgres could not log in over the network with the supplied password"
[ "$got" = "postgres" ] || die "unexpected answer over the network: $got"
ok "with OCIGER_POSTGRES_PASSWORD set: postgres logs in over the network with it"
if out="$(psql_remote "$C2" "not-$PASSWORD" -U postgres -c 'SELECT 1' 2>&1)"; then die "postgres logged in with the WRONG password: $out"; fi
ok "and a wrong password is refused"

# ─────────────────────────────────────────────────────────────────────────────
step "⑧ /mcp can be started off"
code="$(http -X POST "http://localhost:$P2/mcp" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')"
[ "$code" = "503" ] || die "with CONSOLE_MCP=off, POST /mcp answered $code, expected 503"
[ "$(api "$P2" /api/door | json "d['outcome']")" = "result" ] || die "with /mcp off the console's own door stopped answering"
ok "CONSOLE_MCP=off: /mcp answers 503 while the console itself keeps working"

# ─────────────────────────────────────────────────────────────────────────────
step "⑨ a mistyped access setting stops the boot before the database exists"
docker run -d --name "$C3" --label "io.sporaxis.ociger=$OWN" -e OCIGER_PG_HBA_REMOTE=scram "$IMAGE" >/dev/null
state=""
for _ in $(seq 1 40); do
  state="$(docker inspect -f '{{.State.Status}}' "$C3")"
  [ "$state" = "exited" ] && break
  sleep 1
done
[ "$state" = "exited" ] || die "a container started with OCIGER_PG_HBA_REMOTE=scram is still $state; it must refuse to start"
[ "$(docker inspect -f '{{.State.ExitCode}}' "$C3")" != "0" ] || die "the refused boot exited 0"
# Read the log once into a variable: `docker logs | grep -q` under pipefail can
# fail when grep stops reading early, which would report a refusal that worked
# as one that did not.
refusal="$(docker logs "$C3" 2>&1)"
case "$refusal" in *OCIGER_PG_HBA_REMOTE*) ;; *) die "the refusal does not name OCIGER_PG_HBA_REMOTE" ;; esac
case "$refusal" in *'database system is ready to accept connections'*) die "PostgreSQL started despite the bad setting" ;; esac
case "$refusal" in *'The database cluster will be initialized'*) die "initdb ran before the bad setting was refused" ;; esac
ok "OCIGER_PG_HBA_REMOTE=scram: refused by name, before initdb, non-zero exit"

# ─────────────────────────────────────────────────────────────────────────────
step "⑩ what is NOT in this image"
docker run --rm --entrypoint /bin/sh "$IMAGE" -c '
  for f in /usr/lib/postgresql/18/lib/pgck.so /usr/local/bin/nats-server /etc/nats /ontology /command/s6-svscan; do
    [ -e "$f" ] && { echo "FOUND $f"; exit 1; }
  done
  exit 0' || die "the image carries a file that belongs to another bundle"
ok "no pgCK, no NATS, no ontology tree, no s6"
got="$(psql_in "$C1" -c "SELECT string_agg(extname, ',' ORDER BY extname) FROM pg_extension")"
[ "$got" = "pgrdf,plpgsql" ] || die "unexpected extensions installed: $got"
ok "extensions installed: $got"

# ─────────────────────────────────────────────────────────────────────────────
step "⑪ docker's own health verdict"
h=""
for _ in $(seq 1 75); do
  h="$(docker inspect -f '{{.State.Health.Status}}' "$C1")"
  [ "$h" = "healthy" ] && break
  [ "$h" = "unhealthy" ] && break
  sleep 1
done
[ "$h" = "healthy" ] || die "docker reports the container '$h', expected healthy"
ok "docker reports the container healthy"

printf '\nsmoke-pg18-pgrdf-console: PASS (%d checks) — %s\n' "$n" "$IMAGE"

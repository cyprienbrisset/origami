#!/bin/bash
# Bench Origami contre un moteur de référence, piloté par l'infrastructure locale d'un projet
# multi-dépôts réel (docker-compose.yml du dépôt d'outils : 2 Postgres, Mongo, Valkey, Sentinel, RustFS, Keycloak).
#
#   bench/multirepo/run.sh origami|reference <dossier de travail>
#
# Le moteur de référence (tout moteur qui expose l'API Docker) se décrit par l'environnement :
#   REF_SOCKET   socket Docker du moteur ;
#   REF_START    commande qui le démarre, REF_STOP celle qui l'arrête ;
#   REF_PROCESS  motifs pgrep de ses processus sur le Mac (séparés par « | ») ;
#   REF_DATA     dossier de ses données sur le Mac (disque consommé).
#
# Le dossier de travail contient une COPIE du dépôt d'outils, dans « $STACK » (Sentinel réécrit sa configuration :
# le dépôt d'origine n'est jamais touché) et, pour Origami, le catalogue bench.db (projet mrbench,
# importé de cette copie, secret kc-db-password renseigné). Les mesures sont ajoutées en JSON
# (une ligne par mesure) à <dossier>/results-<moteur>.jsonl.
#
# Les deux moteurs sont réglés à l'identique avant l'appel (8 Gio, 8 CPU, sans Kubernetes)
# et tournent l'un après l'autre : un seul moteur démarré à la fois.
#
# Scénario :
#   1. démarrage à froid du moteur → Docker répond ;
#   2. images tirées (non chronométré : dépend du réseau) ;
#   3. main : tout démarrer → Keycloak répond sur localhost:8080 ;
#   4. mémoire après 90 s (Mac : empreinte des processus du moteur ; VM : mémoire utilisée) ;
#   5. 2 M de lignes dans Postgres, puis une branche qui part de ces données (f1 modifie Postgres) ;
#   6. trois branches en marche (f2 modifie Keycloak) : conteneurs, mémoire ;
#   7. f1 et f2 mises en pause (référence : docker pause ; Origami : origami sleep) : mémoire ;
#   8. disque consommé sur le Mac.
set -euo pipefail

ENGINE=$1
WORK=$2
ORIGAMI_BIN=${ORIGAMI_BIN:-$(cd "$(dirname "$0")/../.." && pwd)/.build/debug/origami}
ENGINE_BIN=${ENGINE_BIN:-$(cd "$(dirname "$0")/../.." && pwd)/.build/debug/origami-engine}
RESULTS="$WORK/results-$ENGINE.jsonl"
STACK=${STACK:-dev-stack}
ROWS=${ROWS:-2000000}
: > "$RESULTS"

now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print(round(time.time() - $1, 2))"; }
record() { echo "{\"engine\":\"$ENGINE\",\"metric\":\"$1\",\"value\":$2,\"unit\":\"$3\"}" | tee -a "$RESULTS"; }
wait_for() { # wait_for <délai max> <commande…>
    local limit=$1; shift
    local start; start=$(date +%s)
    until "$@" >/dev/null 2>&1; do
        [ $(( $(date +%s) - start )) -gt "$limit" ] && { echo "délai dépassé : $*" >&2; return 1; }
        sleep 0.5
    done
}

case $ENGINE in
    origami)
        export DOCKER_HOST="unix://$HOME/.origami/run/docker.sock"
        codesign -d --entitlements - "$ENGINE_BIN" 2>&1 | grep -q virtualization \
            || { echo "moteur non signé : ./scripts/build-engine.sh" >&2; exit 1; }
        export ORIGAMI_PORTFOLIO="$WORK/bench.db" ORIGAMI_PROJECT=mrbench
        o() { "$ORIGAMI_BIN" "$@"; }
        engine_pids() { pgrep -f "origami-engine run"; pgrep -f "com.apple.Virtualization.VirtualMachine"; }
        disk_kb() { du -sk "$HOME/.origami/data" | cut -f1; }
        start_engine() { nohup "$ENGINE_BIN" run > "$WORK/engine.log" 2>&1 & }
        stop_engine() {
            [ -f "$HOME/.origami/run/engine.pid" ] && kill -TERM "$(cat "$HOME/.origami/run/engine.pid")" 2>/dev/null || true
            wait_for 60 sh -c '! pgrep -f "origami-engine run"'
        }
        container() { echo "origami-mrbench-$1-$2"; } # branche service
        # Catalogue neuf à chaque passage (le secret kc-db-password reste dans le trousseau).
        rm -f "$WORK"/bench.db*
        o import "$WORK/$STACK" --project mrbench --allow-host-mounts >/dev/null
        reset() {
            docker ps -aq --filter name=origami-mrbench | xargs docker rm -f >/dev/null 2>&1 || true
            docker volume ls -q | grep mrbench | xargs docker volume rm >/dev/null 2>&1 || true
        }
        ;;
    reference)
        : "${REF_SOCKET:?REF_SOCKET : socket Docker du moteur de référence}" "${REF_START:?REF_START}" "${REF_STOP:?REF_STOP}" "${REF_PROCESS:?REF_PROCESS}"
        export DOCKER_HOST="unix://$REF_SOCKET"
        engine_pids() { IFS='|' read -ra patterns <<< "$REF_PROCESS"; for p in "${patterns[@]}"; do pgrep -f "$p"; done; }
        disk_kb() { du -sk "${REF_DATA:-/dev/null}" 2>/dev/null | cut -f1; }
        start_engine() { sh -c "$REF_START" >/dev/null; }
        stop_engine() { sh -c "$REF_STOP" >/dev/null 2>&1 || true; }
        container() { echo "mr-$1-$2-1"; }
        # Compose normalisé : sans container_name (sinon deux branches entrent en conflit) ; seule main
        # publie ses ports sur le Mac, comme chez Origami (branche active).
        docker compose -f "$WORK/$STACK/docker-compose.yml" config --format json > "$WORK/compose.json"
        python3 - "$WORK" <<'EOF'
import json, sys, copy
work = sys.argv[1]
base = json.load(open(f"{work}/compose.json"))
for service in base["services"].values():
    service.pop("container_name", None)
# `compose config` écrit les noms complets (<dépôt>_mongodb-data) : sans les retirer, les trois
# projets partageraient volumes et réseaux. Retirés, chaque projet a les siens (mr-f1_mongodb-data).
for section in ("volumes", "networks"):
    for item in (base.get(section) or {}).values():
        if isinstance(item, dict):
            item.pop("name", None)
for branch in ("main", "f1", "f2"):
    doc = copy.deepcopy(base)
    doc.pop("name", None)
    for name, service in doc["services"].items():
        if branch != "main":
            service.pop("ports", None)
        if branch == "f1" and name == "postgres":
            service.setdefault("environment", {})["TZ"] = "UTC"
        if branch == "f2" and name == "keycloak":
            service.setdefault("environment", {})["KC_LOG_LEVEL"] = "warn"
    json.dump(doc, open(f"{work}/compose-{branch}.json", "w"))
EOF
        compose() { docker compose -p "mr-$1" -f "$WORK/compose-$1.json" --project-directory "$WORK/$STACK" "${@:2}"; }
        reset() { for b in f2 f1 main; do compose $b down -v >/dev/null 2>&1 || true; done; }
        ;;
    *) echo "moteur : origami ou reference" >&2; exit 2 ;;
esac

host_mb() { # mémoire résidente (RSS) cumulée des processus du moteur sur le Mac, en Mio.
    # RSS et non phys_footprint : selon le moteur, la mémoire de la VM n'apparaît pas dans l'empreinte.
    local pids; pids=$(engine_pids | sort -u | paste -sd, -)
    [ -z "$pids" ] && { echo 0; return; }
    ps -o rss= -p "$pids" | awk '{ s += $1 } END { printf "%d", s / 1024 }'
}
guest_mb() { docker run --rm alpine sh -c "free -m | awk '/Mem:/ {print \$3}'"; }
running() { docker ps -q | wc -l | tr -d ' '; }
keycloak_up() { curl -fsS -o /dev/null --max-time 2 http://127.0.0.1:8080/realms/master; }
sql() { docker exec "$(container "$1" postgres)" psql -U admin -d config -tAc "$2"; }
memory_point() {
    sleep "${1:-90}"
    record "$2.host_mb" "$(host_mb)" "MiB"
    record "$2.guest_mb" "$(guest_mb)" "MiB"
    record "$2.containers" "$(running)" "conteneurs"
    docker ps -a --format '{{.Names}}\t{{.Status}}' | sort > "$WORK/status-$ENGINE-$2.txt"
}

echo "== $ENGINE : démarrage à froid"
stop_engine
sleep 3
t=$(now); start_engine; wait_for 300 docker info
record cold_start "$(since "$t")" s
reset
memory_point 20 idle

echo "== $ENGINE : images"
for image in postgres:16-alpine mongo:7 valkey/valkey:7.2-alpine rustfs/rustfs:latest quay.io/keycloak/keycloak:26.0 alpine; do
    docker image inspect "$image" >/dev/null 2>&1 || docker pull -q "$image" >/dev/null
done

echo "== $ENGINE : main"
t=$(now)
if [ "$ENGINE" = origami ]; then o up main >/dev/null; else compose main up -d --quiet-pull 2>&1 | grep -iE "error" || true; fi
record up_main.command "$(since "$t")" s
wait_for 400 keycloak_up
record up_main.keycloak_ready "$(since "$t")" s
memory_point 90 one_branch

echo "== $ENGINE : entrées-sorties"
# fsync dans un volume (ce que paient les bases de données) : outil de Postgres, 2 s par méthode.
docker volume create bench-fsync >/dev/null
# Sortie capturée en entier puis lue : un awk qui s'arrête tôt casserait le tube (pipefail).
fsync_output=$(docker run --rm -v bench-fsync:/d postgres:16-alpine pg_test_fsync -f /d/t -s 2 2>/dev/null || true)
fsyncs=$(printf '%s\n' "$fsync_output" | awk '$1 == "fdatasync" && !done { print int($2); done = 1 }')
docker volume rm bench-fsync >/dev/null
record io.fsync_per_s "${fsyncs:-0}" "fsync/s"
# Lecture de 5 000 petits fichiers du Mac montés dans un conteneur (code monté en direct).
FILES="$WORK/files"
if [ ! -d "$FILES" ]; then
    mkdir -p "$FILES"
    python3 -c "import os,sys; [open(os.path.join(sys.argv[1], f'f{i}.txt'),'w').write('x'*2048) for i in range(5000)]" "$FILES"
fi
t=$(now)
docker run --rm -v "$FILES:/d:ro" alpine sh -c 'cat /d/* > /dev/null'
record io.read_5000_files "$(since "$t")" s

echo "== $ENGINE : données et branche f1"
wait_for 60 sql main "SELECT 1"
sql main "DROP TABLE IF EXISTS items; CREATE TABLE items (id integer PRIMARY KEY, label text); INSERT INTO items SELECT g, md5(g::text) FROM generate_series(1, $ROWS) g; CHECKPOINT;" >/dev/null
record data.pg_mb "$(sql main "SELECT pg_database_size('config') / 1048576")" MiB
t=$(now)
if [ "$ENGINE" = origami ]; then
    o branch create f1 >/dev/null
    o show main > "$WORK/main.json"
    python3 - "$WORK" <<'EOF'
import json, sys
work = sys.argv[1]
doc = json.load(open(f"{work}/main.json"))
for facet in doc["facets"]:
    if facet["name"] == "postgres":
        facet["spec"].setdefault("env", {})["TZ"] = "UTC"
json.dump({"facets": doc["facets"]}, open(f"{work}/f1.json", "w"))
EOF
    o commit -f "$WORK/f1.json" -m "TZ" -b f1 >/dev/null
    o up f1 >/dev/null
else
    # Sans copie-à-l'écriture : arrêter la base de main (copie cohérente), copier le volume, relancer.
    docker volume create mr-f1_postgres-data >/dev/null
    docker stop "$(container main postgres)" >/dev/null
    docker run --rm -v mr-main_postgres-data:/from -v mr-f1_postgres-data:/to alpine cp -a /from/. /to/
    docker start "$(container main postgres)" >/dev/null
    compose f1 up -d 2>&1 | grep -iE "error" || true
fi
wait_for 120 sql f1 "SELECT count(*) FROM items"
record branch_with_data "$(since "$t")" s
[ "$(sql f1 'SELECT count(*) FROM items')" = "$ROWS" ] && echo "  f1 voit les $ROWS lignes"

echo "== $ENGINE : trois branches"
t=$(now)
if [ "$ENGINE" = origami ]; then
    o branch create f2 >/dev/null
    python3 - "$WORK" <<'EOF'
import json, sys
work = sys.argv[1]
doc = json.load(open(f"{work}/main.json"))
for facet in doc["facets"]:
    if facet["name"] == "keycloak":
        facet["spec"].setdefault("env", {})["KC_LOG_LEVEL"] = "warn"
json.dump({"facets": doc["facets"]}, open(f"{work}/f2.json", "w"))
EOF
    o commit -f "$WORK/f2.json" -m "logs" -b f2 >/dev/null
    o up f2 >/dev/null
else
    compose f2 up -d 2>&1 | grep -iE "error" || true
fi
record up_f2.command "$(since "$t")" s
memory_point 90 three_branches

echo "== $ENGINE : f1 et f2 en pause"
if [ "$ENGINE" = origami ]; then
    o sleep f1 f2 >/dev/null
else
    compose f1 pause >/dev/null 2>&1; compose f2 pause >/dev/null 2>&1
fi
memory_point 60 two_paused

echo "== $ENGINE : nettoyage"
if [ "$ENGINE" = origami ]; then
    o down f1 >/dev/null 2>&1 || true; o down f2 >/dev/null 2>&1 || true; o down main >/dev/null 2>&1 || true
else
    for b in f2 f1 main; do compose $b unpause >/dev/null 2>&1 || true; compose $b down -v >/dev/null 2>&1 || true; done
fi
echo "Résultats : $RESULTS"

#!/bin/sh
# Essai des données par branche (PRD §23.2 : D1 volumes copie-à-l'écriture, D2 instantanés liés
# aux commits, D3 diff de schéma) sur la vraie VM.
#
# Prérequis : système invité reconstruit (./scripts/build-guest.sh : origami-guestd, btrfs), moteur
# à jour redémarré (origami-engine run : il crée ~/.origami/data/volumes.img et relaie
# ~/.origami/run/guestd.sock), CLI construite (swift build). Réseau requis pour tirer postgres:17-alpine.
#
#   ./scripts/try-cow-volumes.sh             essai complet (≈ 2 min), tout est supprimé à la fin
#   KEEP=1 ./scripts/try-cow-volumes.sh      garde projet, conteneurs et volumes pour inspection
#   ORIGAMI=/chemin/origami ./scripts/…      autre binaire de la CLI (défaut : .build/debug/origami)
#
# L'essai travaille dans un catalogue temporaire (ORIGAMI_PORTFOLIO dans un dossier jetable) :
# le catalogue de l'utilisateur n'est jamais touché. Il crée un projet « essai-cow-<aléa> » avec une
# base Postgres sans mot de passe (POSTGRES_HOST_AUTH_METHOD=trust, réseau interne seulement) et vérifie :
#   1. l'agent invité : commandes « subvolume », disque btrfs prêt, noms dangereux refusés ;
#   2. D1 : le volume de main est un sous-volume (volume Docker lié à /var/lib/origami/volumes/…) ;
#      une branche qui diverge reçoit un instantané (et non une copie) en quelques secondes, avec
#      les données de main ; les écritures restent isolées ; la taille exclusive du clone est petite ;
#   3. D2 : origami snapshot fige main (lecture seule), snapshot list donne la taille exclusive,
#      restore --with-data ramène les données effacées, checkout -b … --with-data part d'un tag ;
#   4. D3 : une table ajoutée dans la branche apparaît dans la vérification « schema » de la demande.
set -eu
cd "$(dirname "$0")/.."

ORIGAMI="${ORIGAMI:-$PWD/.build/debug/origami}"
RUN="$HOME/.origami/run"
GUEST="$RUN/guestd.sock"
export DOCKER_HOST="unix://$RUN/docker.sock"
WORK=$(mktemp -d)
export ORIGAMI_PORTFOLIO="$WORK/portfolio.sqlite"
PROJECT="essai-cow-$(uuidgen | tr 'A-F' 'a-f' | cut -c1-6)"
export ORIGAMI_PROJECT="$PROJECT"
ROWS=200000

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok() { printf '  \033[32m✔\033[0m %s\n' "$*"; }
ko() { printf '  \033[31m✘\033[0m %s\n' "$*"; FAILED=1; }
FAILED=0

# Une requête à l'agent invité (une ligne, une ligne JSON en réponse).
ask() { printf '%s\n' "$*" | nc -U -w 5 "$GUEST" | head -n 1; }
# json EXPR : évalue une expression écrite dans ce script (jamais une donnée reçue) sur l'entrée JSON.
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {'d': d}))" "$1"; }
o() { "$ORIGAMI" "$@"; }
db() { echo "origami-$PROJECT-$1-db"; }
# sql BRANCHE REQUÊTE : une requête dans la base de la branche (sortie brute, sans en-tête).
sql() { docker exec "$(db "$1")" psql -X -q -t -A -U postgres -d postgres -c "$2"; }
wait_db() {
    for _ in $(seq 1 60); do
        docker exec "$(db "$1")" pg_isready -q -U postgres 2>/dev/null && return 0
        sleep 1
    done
    ko "la base de $1 n'a pas démarré"; return 1
}

cleanup() {
    [ "${KEEP:-0}" = 1 ] && { echo "Conservé : projet $PROJECT, catalogue $ORIGAMI_PORTFOLIO"; return; }
    o down >/dev/null 2>&1 || true
    for id in $(o snapshot list --json 2>/dev/null | json '" ".join(i["id"] for i in d)' 2>/dev/null); do
        o snapshot delete "$id" >/dev/null 2>&1 || true
    done
    for volume in $(docker volume ls -q --filter "name=origami-$PROJECT-"); do
        sub=$(docker volume inspect -f '{{index .Labels "dev.origami.subvolume"}}' "$volume" 2>/dev/null || true)
        docker volume rm -f "$volume" >/dev/null 2>&1 || true
        [ -n "$sub" ] && ask "subvolume delete $sub" >/dev/null
    done
    rm -rf "$WORK"
    return 0
}
trap cleanup EXIT

[ -x "$ORIGAMI" ] || { echo "CLI absente : swift build (ou ORIGAMI=…)" >&2; exit 1; }
[ -S "$RUN/docker.sock" ] || { echo "Moteur arrêté : origami-engine run" >&2; exit 1; }
[ -S "$GUEST" ] || { echo "Pas de $GUEST : moteur trop ancien ?" >&2; exit 1; }

say "1. Agent invité"
hello=$(ask hello)
echo "$hello" | grep -q '"subvolume snapshot"' && ok "origami-guestd répond" || ko "hello : $hello"
[ "$(echo "$hello" | json 'd["result"]["facts"]["volumes"]["ready"]')" = True ] \
    && ok "disque des volumes en btrfs, monté sur $(echo "$hello" | json 'd["result"]["facts"]["volumes"]["root"]')" \
    || ko "disque des volumes non prêt (console : origami-engine console)"
for bad in "subvolume create .." "subvolume create a/b" "subvolume delete ../docker" "subvolume snapshot x y rw" "subvolume create A"; do
    echo "$(ask "$bad")" | grep -q '"ok":false' && ok "refusé : $bad" || ko "accepté à tort : $bad"
done

say "2. D1 : volumes copie-à-l'écriture"
o project create "$PROJECT" >/dev/null
cat > "$WORK/v1.json" <<'EOF'
{"facets": [
  {"kind": "volume", "name": "pgdata"},
  {"kind": "container", "name": "db", "dependsOn": ["pgdata"], "spec": {
    "image": "postgres:17-alpine",
    "env": {"POSTGRES_HOST_AUTH_METHOD": "trust"},
    "mounts": {"/var/lib/postgresql/data": "volume:pgdata"}}},
  {"kind": "container", "name": "app", "dependsOn": ["db"], "spec": {
    "image": "postgres:17-alpine", "command": ["sleep", "infinity"], "env": {"APP_VERSION": "1"}}}
]}
EOF
o commit -f "$WORK/v1.json" -m "Base Postgres" >/dev/null
o up main
wait_db main
sql main "CREATE TABLE items (id integer PRIMARY KEY, label text); INSERT INTO items SELECT g, md5(g::text) FROM generate_series(1, $ROWS) g;"
volume="origami-$PROJECT-main-pgdata"
device=$(docker volume inspect -f '{{index .Options "device"}}' "$volume")
sub=$(docker volume inspect -f '{{index .Labels "dev.origami.subvolume"}}' "$volume")
case "$device" in /var/lib/origami/volumes/*) ok "volume de main lié au sous-volume $sub" ;; *) ko "volume de main ordinaire (device=$device)" ;; esac
main_usage=$(ask "subvolume usage $sub")
echo "  main : $(echo "$main_usage" | json 'd["result"]')"

o tag essai-v1 main >/dev/null
o branch create feature >/dev/null
# feature change l'application, pas la base : la base (avec état) est dupliquée telle quelle,
# sa configuration reste identique à celle de main (condition du diff de schéma, étape 4).
sed 's/"APP_VERSION": "1"/"APP_VERSION": "2"/' "$WORK/v1.json" > "$WORK/v2.json"
o commit -f "$WORK/v2.json" -m "Application v2" -b feature >/dev/null
start=$(date +%s)
out=$(o up feature)
echo "$out"
elapsed=$(( $(date +%s) - start ))
echo "$out" | grep -q "branchées par instantané" && ok "branche feature branchée par instantané ($elapsed s pour démarrer)" \
    || ko "pas d'instantané pour feature"
echo "$out" | grep -q "données copiées" && ko "copie complète au lieu d'un instantané" || true
wait_db feature
[ "$(sql feature 'SELECT count(*) FROM items')" = "$ROWS" ] && ok "feature voit les $ROWS lignes de main" || ko "données absentes dans feature"
sql feature "INSERT INTO items VALUES (0, 'feature seulement'); CHECKPOINT;"
[ "$(sql main 'SELECT count(*) FROM items')" = "$ROWS" ] && ok "écritures de feature isolées de main" || ko "main voit les écritures de feature"
feature_sub=$(docker volume inspect -f '{{index .Labels "dev.origami.subvolume"}}' "origami-$PROJECT-feature-pgdata")
usage=$(ask "subvolume usage $feature_sub")
echo "  feature : $(echo "$usage" | json 'd["result"]')"
[ "$(echo "$usage" | json 'd["result"]["shared"] > d["result"]["exclusive"]')" = True ] \
    && ok "le clone partage l'essentiel de ses blocs avec main" || ko "le clone ne partage pas ses blocs"

say "3. D2 : instantanés liés aux commits"
o snapshot main -m "jeu de données v1"
o snapshot list
o snapshot list --json | json 'd[0]["exclusiveBytes"] is not None' | grep -q True && ok "taille exclusive affichée" || ko "taille exclusive inconnue"
imprint=$(o snapshot list --json | json 'd[0]["id"]')
ro=$(ask "subvolume list" | json '[n for n in d["result"]["names"] if n.startswith("imprint-'"$imprint"'")][0]')
docker run --rm -v "/var/lib/origami/volumes/$ro:/d" alpine:3.22 touch /d/x 2>/dev/null \
    && ko "instantané inscriptible" || ok "instantané en lecture seule ($ro)"
sql main "DELETE FROM items;"
[ "$(sql main 'SELECT count(*) FROM items')" = 0 ] && ok "main vidée"
o restore essai-v1 --with-data -b main --yes
wait_db main
[ "$(sql main 'SELECT count(*) FROM items')" = "$ROWS" ] && ok "restore --with-data : $ROWS lignes revenues" || ko "données non restaurées"
o checkout -b depuis-tag essai-v1 --with-data
wait_db depuis-tag
[ "$(sql depuis-tag 'SELECT count(*) FROM items')" = "$ROWS" ] && ok "checkout -b … --with-data : branche partie du tag avec ses données" || ko "données absentes dans depuis-tag"
o checkout main >/dev/null
o down depuis-tag >/dev/null

say "4. D3 : diff de schéma dans une demande"
sql feature "CREATE TABLE sessions (id integer, token text);"
o request open feature --into main -t "Sessions" >/dev/null
o request show 1
o request show 1 --json > "$WORK/request.json"
json '[c["status"] for c in d["checks"] if c["id"] == "schema"]' < "$WORK/request.json" | grep -q "info" \
    && ok "vérification « schema » informative" || ko "vérification « schema » absente"
json 'any("sessions" in l for s in d["schema"] for l in s.get("added", []))' < "$WORK/request.json" | grep -q True \
    && ok "table ajoutée visible dans le diff" || ko "table ajoutée absente du diff"
o down feature >/dev/null
o request show 1 --json | json '[s["compared"] for s in d["schema"]]' | grep -q False \
    && ok "branche arrêtée : « non comparé »" || ko "comparaison avec une branche arrêtée"

say "Bilan"
[ "$FAILED" = 0 ] && echo "Tout est conforme." || { echo "Des vérifications ont échoué."; exit 1; }

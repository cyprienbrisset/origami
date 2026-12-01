#!/bin/sh
# Crée un catalogue de démonstration : ./scripts/demo.sh /tmp/origami-demo.sqlite
set -e
cd "$(dirname "$0")/.."
export ORIGAMI_PORTFOLIO=${1:?chemin du catalogue}
rm -f "$ORIGAMI_PORTFOLIO"*
swift build --product origami >/dev/null
O=.build/debug/origami
TMP=$(mktemp -d)
stack() { # image_api memoire image_postgres [redis]
    REDIS=""
    [ -n "$4" ] && REDIS=',{"kind":"container","name":"redis","spec":{"image":"redis:7"}}'
    cat > "$TMP/stack.json" <<JSON
{"facets":[
 {"kind":"network","name":"backend"},
 {"kind":"container","name":"api","spec":{"image":"$1","resources":{"memory":"$2","cpu":"1"},"env":{"LOG_LEVEL":"info"}},"dependsOn":["postgres","backend"]},
 {"kind":"container","name":"postgres","spec":{"image":"$3"}},
 {"kind":"volume","name":"postgres-data","spec":{"storage":"copy-on-write","size":"10Gi"}},
 {"kind":"secretReference","name":"db-password","spec":{"ref":"keychain://origami/project-api/db"}}$REDIS
]}
JSON
    echo "$TMP/stack.json"
}
$O project create project-api
$O commit -f "$(stack api:1.3.0 512Mi postgres:16)" -m "Stack initiale"
$O commit -f "$(stack api:1.4.0 512Mi postgres:16)" -m "API 1.4"
$O tag v1.4
$O branch protect main
$O branch create feature/auth
$O commit -b feature/auth -f "$(stack api:1.5.0 1Gi postgres:16)" -m "API 1.5 avec OAuth"
$O branch create feature/cache
$O commit -b feature/cache -f "$(stack api:1.4.0 512Mi postgres:16 redis)" -m "Ajout de Redis"
$O branch protect main --off
$O commit -f "$(stack api:1.4.0 2Gi postgres:17)" -m "Postgres 17 et 2 Gi"
$O branch protect main
$O merge feature/auth --resolve 'container/api:spec.resources.memory="2Gi"' --yes
$O branch create qa/regression --from v1.4
$O commit -b qa/regression -f "$(stack api:1.4.1 512Mi postgres:16)" -m "Correctif de régression"
# Demande de fusion ouverte, avec discussion.
$O request open feature/cache --into main --title "Cache Redis devant l'API" --message "Ajoute Redis pour les sessions."
$O request comment 1 --message "Penser à fixer la version de Redis." --facet container/redis
rm -rf "$TMP"

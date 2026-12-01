#!/bin/sh
# Essai du pliage profond (mémoire et CPU, PRD §23.3) sur la vraie VM.
#
# Prérequis : système invité reconstruit (./scripts/build-guest.sh, pour origami-guestd et zram),
# moteur démarré (origami-engine run, dans un autre terminal, pour voir ses journaux « pliage : »).
# Pour l'essai, régler dans ~/.origami/engine.json : "deepFolding": {"hibernateAfterMinutes": 1}
# (et "memoryBalloon": true pour le ballon), puis redémarrer le moteur.
#
#   ./scripts/try-fold-memory.sh            essai complet (≈ 4 min), conteneurs supprimés à la fin
#   KEEP=1 ./scripts/try-fold-memory.sh     garde les conteneurs pour inspection
#
# L'essai crée trois « branches » factices d'un projet factice, par étiquettes Docker seulement
# (rien n'est écrit dans le catalogue Origami) :
#   A : 3 conteneurs Python, port 18080 publié (branche active) ;
#   B : 3 conteneurs Python, sans port (branche de fond) ;
#   C : 1 conteneur commun à A et B.
# Il vérifie : agent invité et zram, poids CPU (R1), memory.high (M2), KSM (M3), coûts publiés
# (M6, branches.json), endormissement et réclamation vers zram (M1), réveil par une connexion
# entrante avec mesure du délai (M1), cible du ballon (M7).
set -eu

RUN="$HOME/.origami/run"
GUEST="$RUN/guestd.sock"
export DOCKER_HOST="unix://$RUN/docker.sock"
IMAGE=python:3.13-alpine
PORT=18080
SHEET=$(uuidgen); A=$(uuidgen); B=$(uuidgen)
PREFIX="origami-essai-pliage"

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok() { printf '  \033[32m✔\033[0m %s\n' "$*"; }
ko() { printf '  \033[31m✘\033[0m %s\n' "$*"; FAILED=1; }
FAILED=0

# Une requête à l'agent invité (une ligne, une ligne JSON en réponse).
ask() { printf '%s\n' "$*" | nc -U -w 3 "$GUEST" | head -n 1; }
# json EXPR : évalue une expression écrite dans ce script (jamais une donnée reçue) sur la réponse JSON.
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {'d': d}))" "$1"; }

cleanup() {
    [ "${KEEP:-0}" = 1 ] && { echo "Conteneurs conservés (préfixe $PREFIX)."; return; }
    ids=$(docker ps -aq --filter "label=dev.origami.sheet=$SHEET")
    [ -n "$ids" ] && docker rm -f $ids >/dev/null
    return 0
}
trap cleanup EXIT

[ -S "$RUN/docker.sock" ] || { echo "Moteur arrêté : origami-engine run" >&2; exit 1; }
[ -S "$GUEST" ] || { echo "Pas de $GUEST : moteur trop ancien ?" >&2; exit 1; }

say "Agent invité et zram"
hello=$(ask hello)
echo "$hello" | grep -q '"memory reclaim"' && ok "origami-guestd répond ($(echo "$hello" | json 'len(d["result"]["commands"])') commandes)" || ko "hello : $hello"
zram=$(ask zram stat)
echo "  $zram"
[ "$(echo "$zram" | json 'd["result"]["enabled"]')" = True ] && ok "zram actif ($(echo "$zram" | json 'd["result"]["algorithm"]'))" || ko "zram inactif"
for bad in "memory stat ../../etc" "memory high $(printf 'a%.0s' $(seq 64)) 1" "cpu weight x 0" "ksm tune 1 1"; do
    echo "$(ask "$bad")" | grep -q '"ok":false' && ok "refusé : $bad" || ko "accepté à tort : $bad"
done

say "Trois branches factices ($IMAGE)"
docker pull -q $IMAGE >/dev/null
SCRIPT='import json, decimal, http.server, socketserver, sqlite3, email, xml.dom.minidom
data = [str(i) * 64 for i in range(20000)]
socketserver.TCPServer.allow_reuse_address = True
http.server.HTTPServer(("", 8000), http.server.SimpleHTTPRequestHandler).serve_forever()'
run() { # nom branches [port]
    publish=""; [ -n "${3:-}" ] && publish="-p $3:8000"
    docker run -d --name "$PREFIX-$1" $publish --memory 256m \
        --label dev.origami.sheet="$SHEET" --label dev.origami.flaps="$2" \
        $IMAGE python -c "$SCRIPT" >/dev/null
}
run a1 "$A" $PORT; run a2 "$A"; run a3 "$A"
run b1 "$B"; run b2 "$B"; run b3 "$B"
run c1 "$A,$B"
cid() { docker inspect -f '{{.Id}}' "$PREFIX-$1"; }
ok "7 conteneurs démarrés ; attente de deux passages du moteur (≈ 35 s)"
sleep 35

say "Poids CPU (R1) et memory.high (M2)"
for c in a1 b1 c1; do
    weight=$(ask cpu stat "$(cid $c)" | json 'd["result"]["weight"]')
    echo "  $c : cpu.weight=$weight"
done
[ "$(ask cpu stat "$(cid a1)" | json 'd["result"]["weight"]')" -ge 1000 ] && ok "branche active à 1000" || ko "poids de la branche active"
[ "$(ask cpu stat "$(cid b1)" | json 'd["result"]["weight"]')" -le 100 ] && ok "branche de fond à 100" || ko "poids de la branche de fond"
high=$(ask memory stat "$(cid b1)" | json 'd["result"]["high"]')
[ "$high" != -1 ] && ok "memory.high de b1 abaissé à $((high >> 20)) Mio" || echo "  memory.high de b1 encore « max » (dépend de la PSI ; voir les journaux « pliage : »)"
[ "$(ask memory stat "$(cid a1)" | json 'd["result"]["high"]')" = -1 ] && ok "aucun plafond pour la branche active" || ko "plafond sur la branche active"

say "KSM (M3) et coûts publiés (M6)"
ask ksm stat
[ -f "$RUN/branches.json" ] && ok "branches.json publié ($(stat -f %Lp "$RUN/branches.json"))" || ko "branches.json absent"
python3 - "$RUN/branches.json" "$A" "$B" <<'EOF'
import json, sys
ledger = json.load(open(sys.argv[1]))
for flap, name in ((sys.argv[2], "A"), (sys.argv[3], "B")):
    cost = next((c for c in ledger["flaps"] if c["flap"].lower() == flap.lower()), None)
    if cost:
        print(f"  {name} : {cost['state']}, propre {cost['ownBytes'] >> 20} Mio, commun {cost['sharedBytes'] >> 20} Mio, "
              f"KSM {cost['ksmMergedBytes'] >> 20} Mio, CPU {cost['cpuPercent']:.1f} %")
print(f"  KSM : {ledger.get('ksm')}, ballon : {ledger.get('balloonTargetBytes')} / {ledger.get('configuredBytes')}")
EOF

say "Endormissement explicite de B et réclamation vers zram (M1)"
before=$(ask memory stat "$(cid b1)" | json 'd["result"]["current"]')
docker pause "$PREFIX-b1" "$PREFIX-b2" "$PREFIX-b3" >/dev/null
sleep 20
after=$(ask memory stat "$(cid b1)")
echo "  b1 : $((before >> 20)) Mio → $(($(echo "$after" | json 'd["result"]["current"]') >> 20)) Mio en RAM, swap $(($(echo "$after" | json 'd["result"]["swap"]') >> 20)) Mio, gelé : $(echo "$after" | json 'd["result"]["frozen"]')"
[ "$(echo "$after" | json 'd["result"]["swap"]')" -gt 0 ] && ok "mémoire anonyme partie en zram" || ko "pas de swap pour b1 (swapMax : $(echo "$after" | json 'd["result"]["swapMax"]'))"
docker ps --filter "id=$(cid c1)" --format '{{.Status}}' | grep -vq Paused && ok "c1 (commun à A, éveillée) n'est pas gelé" || ko "c1 gelé à tort"
ask zram stat

say "Réveil par une connexion entrante (M1)"
docker pause "$PREFIX-a1" "$PREFIX-a2" "$PREFIX-a3" "$PREFIX-c1" >/dev/null
sleep 3
start=$(python3 -c 'import time; print(time.time())')
if curl -fsS -o /dev/null --max-time 10 "http://127.0.0.1:$PORT/"; then
    ok "réponse après dégel en $(python3 -c "import time; print(round((time.time() - $start) * 1000))") ms (connexion comprise)"
else
    ko "pas de réponse sur le port $PORT"
fi
docker ps --filter "label=dev.origami.sheet=$SHEET" --format '{{.Names}} {{.Status}}' | sort | sed 's/^/  /'

if grep -Eq '"hibernateAfterMinutes" *: *1[^0-9]' "$HOME/.origami/engine.json" 2>/dev/null; then
    say "Endormissement automatique (hibernateAfterMinutes = 1)"
    docker unpause "$PREFIX-b1" "$PREFIX-b2" "$PREFIX-b3" >/dev/null 2>&1 || true
    echo "  attente de 100 s sans trafic…"
    sleep 100
    docker ps --filter "label=dev.origami.sheet=$SHEET" --format '{{.Names}} {{.Status}}' | sort | sed 's/^/  /'
    docker ps --filter "id=$(cid b1)" --format '{{.Status}}' | grep -q Paused && ok "B endormie automatiquement" || ko "B toujours éveillée"
fi

say "Bilan"
[ "$FAILED" = 0 ] && echo "Tout est conforme." || echo "Des vérifications ont échoué : voir ci-dessus et les journaux du moteur."
exit "$FAILED"

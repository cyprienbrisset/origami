#!/bin/sh
# Une connexion : lit le port demandé, puis relie le flux au service de la VM.
read -r port
case "$port" in
    ''|*[!0-9]*) exit 1 ;;
esac
[ "$port" -ge 1 ] && [ "$port" -le 65535 ] || exit 1
# Ports de Kubernetes (API, services LoadBalancer, listés par l'agent invité) : servis par kube-proxy
# sur l'adresse du nœud, que 127.0.0.1 ne traverse pas.
if [ -f /run/origami/kube-ports ] && grep -qx "$port" /run/origami/kube-ports; then
    node=$(ip -4 -o addr show eth0 | awk '{ sub(/\/.*/, "", $4); print $4; exit }')
    [ -n "$node" ] && exec socat -t 1 - TCP:"$node":"$port"
fi
# -t 1 : quand le service ferme sa connexion (un serveur Node le fait après 5 s d'inactivité), tout
# est fermé une seconde plus tard. La liaison vsock ne transmet pas une fermeture d'un seul sens : avec
# une longue attente, le client du Mac croyait la connexion vivante, et sa requête suivante, envoyée
# dedans, restait sans réponse. Un client qui ferme son seul sens d'envoi n'est pas concerné : la
# liaison ne le transmet pas non plus, socat ne le voit donc jamais.
exec socat -t 1 - TCP:127.0.0.1:"$port"

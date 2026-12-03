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
    [ -n "$node" ] && exec socat -t 86400 - TCP:"$node":"$port"
fi
exec socat -t 86400 - TCP:127.0.0.1:"$port"

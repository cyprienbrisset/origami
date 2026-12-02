#!/bin/sh
# Relais des ports publiés : l'hôte ouvre une connexion vsock sur le port 2378 et écrit
# « <port>\n » ; la suite du flux est reliée à 127.0.0.1:<port> dans la VM.
# Comme pour l'API Docker, seul l'hôte peut se connecter (vsock en boucle locale interdit).
if [ -d /sys/module/vsock_loopback ]; then
    echo "origami[forward]: vsock_loopback chargé, ports non relayés" >&2
    sleep 30
    exit 1
fi
exec socat -t 86400 VSOCK-LISTEN:2378,reuseaddr,fork SYSTEM:/etc/origami/forward-one.sh

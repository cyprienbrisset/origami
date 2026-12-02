#!/bin/sh
# Expose l'API Docker à l'hôte sur le port vsock 2375 (relayé vers ~/.origami/run/docker.sock).
# Seul l'hôte peut s'y connecter : Virtualization.framework réserve les connexions entrantes au
# processus origami-engine, et le vsock en boucle locale est interdit (CONFIG_VSOCKETS_LOOPBACK absent du noyau).
# Refus de démarrer si le module de boucle locale est malgré tout présent.
if [ -d /sys/module/vsock_loopback ]; then
    echo "origami[relay]: vsock_loopback chargé, API Docker non exposée" >&2
    sleep 30
    exit 1
fi
while [ ! -S /var/run/docker.sock ]; do sleep 0.2; done
# -t : après la demi-fermeture côté client (docker run, attach), continuer à transmettre la sortie.
exec socat -t 86400 VSOCK-LISTEN:2375,reuseaddr,fork UNIX-CONNECT:/var/run/docker.sock

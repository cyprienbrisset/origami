#!/bin/sh
# Expose l'API Docker à l'hôte sur le port vsock 2375 (relayé vers ~/.origami/run/docker.sock).
while [ ! -S /var/run/docker.sock ]; do sleep 0.2; done
# -t : après la demi-fermeture côté client (docker run, attach), continuer à transmettre la sortie.
exec socat -t 86400 VSOCK-LISTEN:2375,reuseaddr,fork UNIX-CONNECT:/var/run/docker.sock

#!/bin/sh
# Compteurs mémoire de la VM sur vsock 2379 (lecture seule, hôte uniquement) : une connexion,
# une ligne JSON (mémoire totale et disponible, fusion KSM).
while [ -d /sys/module/vsock_loopback ]; do sleep 30; done
exec socat VSOCK-LISTEN:2379,reuseaddr,fork SYSTEM:/etc/origami/stats-one.sh

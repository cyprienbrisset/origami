#!/bin/sh
# Canal de contrôle (vsock 2377, joignable par l'hôte seulement) : une connexion = arrêt propre.
while [ -d /sys/module/vsock_loopback ]; do sleep 30; done
exec socat VSOCK-LISTEN:2377,reuseaddr SYSTEM:"/sbin/poweroff"

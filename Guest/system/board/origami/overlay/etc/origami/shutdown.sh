#!/bin/sh
# Arrêt propre : laisser Docker arrêter les conteneurs (10 s chacun au plus, --shutdown-timeout),
# puis démonter les disques. L'hôte accorde 30 s à l'arrêt de la VM.
killall -TERM dockerd 2>/dev/null
for _ in $(seq 1 100); do pidof dockerd >/dev/null || break; sleep 0.2; done
sync
umount /var/lib/docker /var/lib/origami/volumes 2>/dev/null
umount /var/lib/origami 2>/dev/null || mount -o remount,ro /var/lib/origami 2>/dev/null

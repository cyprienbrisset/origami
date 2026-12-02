#!/bin/sh
# Arrêt propre : laisser Docker arrêter les conteneurs puis démonter le disque.
killall -TERM dockerd 2>/dev/null
for _ in $(seq 1 50); do pidof dockerd >/dev/null || break; sleep 0.2; done
sync
umount /var/lib/docker /var/lib/origami/volumes 2>/dev/null
# Image du système en service (racine) : le disque ne peut pas être démonté, il passe en lecture seule.
umount /var/lib/origami 2>/dev/null || mount -o remount,ro /var/lib/origami 2>/dev/null

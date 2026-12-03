#!/bin/sh
# Docker Engine, données sur le disque persistant.
# origami-ksm-exec rend toute la mémoire de dockerd et de ses descendants (les conteneurs)
# éligible à la fusion des pages identiques. En mode « mémoire dense » (origami.dense=1),
# il rend aussi le placement mémoire déterministe, et origami-runc fixe l'aléa des runtimes.
if tr ' ' '\n' < /etc/origami/cmdline | grep -qx 'origami.dense=1'; then
    export ORIGAMI_DENSE_MEMORY=1
    echo "origami[dockerd]: mémoire dense active : ASLR et aléa de hachage désactivés dans les conteneurs (denseMemory dans ~/.origami/engine.json)" > /dev/console
fi
if [ -e /run/origami/disk-failed ]; then
    # Relancé par l'init : une pause évite de remplir la console du même message.
    echo "origami[dockerd]: Docker non démarré : $(cat /run/origami/disk-failed) non monté" > /dev/console
    exec sleep 600
fi
echo "origami[dockerd]: [$(cut -d" " -f1 /proc/uptime) s] démarrage de Docker" > /dev/console
# --shutdown-timeout=10 : l'arrêt de la VM (30 s côté Mac) laisse ensuite le temps de démonter les disques.
# --ip6tables=false : les réseaux d'Origami sont en IPv4 seul ; Docker ne refait pas, à chaque démarrage,
# les règles IPv6 de chaque réseau (≈ 20 % de ses appels à iptables, ≈ 3 ms chacun).
exec /usr/local/bin/origami-ksm-exec dockerd --host=unix:///var/run/docker.sock --data-root=/var/lib/docker \
    --add-runtime origami=/usr/local/bin/origami-runc --default-runtime origami --ip6tables=false --log-level=warn \
    --shutdown-timeout=10

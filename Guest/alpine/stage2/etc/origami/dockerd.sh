#!/bin/sh
# Docker Engine, données sur le disque persistant.
# origami-ksm-exec rend toute la mémoire de dockerd et de ses descendants (les conteneurs)
# éligible à la fusion des pages identiques.
exec /usr/local/bin/origami-ksm-exec dockerd --host=unix:///var/run/docker.sock --data-root=/var/lib/docker --log-level=warn

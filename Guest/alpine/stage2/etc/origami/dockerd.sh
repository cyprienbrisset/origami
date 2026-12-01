#!/bin/sh
# Docker Engine, données sur le disque persistant.
exec dockerd --host=unix:///var/run/docker.sock --data-root=/var/lib/docker --log-level=warn

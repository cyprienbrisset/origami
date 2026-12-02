#!/bin/sh
# Après la construction du système, avant l'image : Docker (binaires statiques officiels, empreinte
# vérifiée par build-guest.sh), outils Go d'Origami, points de montage du démarrage.
# ORIGAMI_STAGE : dossier préparé par scripts/build-guest.sh (docker.tgz, bin/, version).
set -eu
TARGET="$1"
STAGE="${ORIGAMI_STAGE:?ORIGAMI_STAGE non défini (lancer scripts/build-guest.sh)}"

tar -xzf "$STAGE/docker.tgz" -C "$TARGET/usr/bin" --strip-components=1 \
    docker/dockerd docker/containerd docker/containerd-shim-runc-v2 docker/runc docker/docker-proxy docker/docker-init
install -d "$TARGET/usr/local/bin"
install -m 755 "$STAGE"/bin/* "$TARGET/usr/local/bin/"

# Chemins attendus par l'agent invité et le runtime OCI d'Origami.
[ -e "$TARGET/sbin/btrfs" ] || ln -sf ../usr/bin/btrfs "$TARGET/sbin/btrfs"
[ -e "$TARGET/usr/sbin/conntrack" ] || ln -sf ../bin/conntrack "$TARGET/usr/sbin/conntrack"
chmod 755 "$TARGET/sbin/origami-init"

# Points de montage de origami-init (racine en lecture seule) et du disque de données.
install -d "$TARGET/.origami/lower" "$TARGET/.origami/upper" "$TARGET/.origami/root" "$TARGET/.origami/base" \
    "$TARGET/var/lib/origami" "$TARGET/etc/origami" "$TARGET/sys/fs/cgroup"
install -m 644 "$STAGE/version" "$TARGET/etc/origami/version"

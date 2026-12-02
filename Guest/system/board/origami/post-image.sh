#!/bin/sh
# Images livrées : noyau et système (squashfs), ce dernier complété à un multiple de 1 Mio pour être
# attaché tel quel comme disque virtio en lecture seule.
set -eu
IMAGES="$BINARIES_DIR"
size=$(stat -c %s "$IMAGES/rootfs.squashfs")
truncate -s $(( (size + 1048575) / 1048576 * 1048576 )) "$IMAGES/rootfs.squashfs"

#!/bin/sh
# Origami — préparation du système invité : réseau, disque de données, paquets, partage.
# Chaque étape porte le temps écoulé depuis le démarrage du noyau (secondes), pour mesurer le démarrage.
log() { echo "origami[boot]: [$(cut -d" " -f1 /proc/uptime) s] $*"; }

param() { tr ' ' '\n' < /etc/origami/cmdline | sed -n "s/^$1=//p" | tail -n 1; }

mount -t tmpfs -o mode=755 run /run
mount -t tmpfs tmpfs /tmp
mkdir -p /sys/fs/cgroup && mount -t cgroup2 cgroup2 /sys/fs/cgroup
mkdir -p /dev/pts /dev/shm && mount -t devpts devpts /dev/pts && mount -t tmpfs shm /dev/shm
hostname origami
echo origami > /etc/hostname

# Les étapes indépendantes tournent en parallèle : réseau (DHCP), modules de Docker et de btrfs.
# Docker démarre (inittab) dès la fin de ce script.
log "chargement des modules"
modprobe -a virtio_net vsock vmw_vsock_virtio_transport virtiofs ext4 2>/dev/null
( ip link set lo up
  ip link set eth0 up
  udhcpc -i eth0 -q -n -t 20 -s /etc/origami/udhcpc.script >/dev/null || log "pas d'adresse DHCP"
  sysctl -q -w net.ipv4.ip_forward=1
  log "réseau prêt" ) &
NETWORK=$!
modprobe -a overlay bridge br_netfilter veth tun nf_nat nf_conntrack iptable_nat iptable_filter \
    xt_MASQUERADE xt_conntrack xt_addrtype virtio_balloon 2>/dev/null &
DOCKER_MODULES=$!
modprobe btrfs 2>/dev/null &
BTRFS_MODULE=$!

# Fusion des pages mémoire identiques entre conteneurs (KSM) : les processus semblables
# (même runtime, mêmes bibliothèques) ne paient leur mémoire commune qu'une fois.
if [ -d /sys/kernel/mm/ksm ]; then
    # Balayage modéré : quelques % d'un cœur au plus, pour ne pas vider la batterie.
    echo 200 > /sys/kernel/mm/ksm/pages_to_scan
    echo 100 > /sys/kernel/mm/ksm/sleep_millisecs
    echo 1 > /sys/kernel/mm/ksm/run
    log "fusion mémoire (KSM) active"
fi

# Swap compressé en mémoire (zram) : la mémoire anonyme des branches endormies et les pages
# froides (memory.reclaim, memory.high) y sont compressées 3 à 4 fois au lieu d'occuper la RAM.
# Taille : origami.zram=<pourcentage de la mémoire de la VM> (zramPercent dans engine.json, 0 = aucun).
ZRAM_PERCENT="$(param origami.zram)"
case "$ZRAM_PERCENT" in ''|*[!0-9]*) ZRAM_PERCENT=50 ;; esac
[ "$ZRAM_PERCENT" -gt 200 ] && ZRAM_PERCENT=200
if [ "$ZRAM_PERCENT" -gt 0 ] && modprobe zram num_devices=1 2>/dev/null && [ -e /sys/block/zram0 ]; then
    # zstd compresse le mieux ; lzo est toujours présent.
    for algorithm in zstd lzo-rle lzo; do
        grep -qw "$algorithm" /sys/block/zram0/comp_algorithm && echo "$algorithm" > /sys/block/zram0/comp_algorithm 2>/dev/null && break
    done
    total_kib="$(awk '$1 == "MemTotal:" { print $2 }' /proc/meminfo)"
    echo "$((total_kib * ZRAM_PERCENT / 100))K" > /sys/block/zram0/disksize
    if mkswap /dev/zram0 >/dev/null 2>&1 && { swapon -p 100 /dev/zram0 2>/dev/null || swapon /dev/zram0; }; then
        # Swap en RAM : lecture page par page, et préférence au swap plutôt qu'au cache de fichiers.
        sysctl -q -w vm.page-cluster=0 vm.swappiness=100
        log "swap compressé (zram, $(sed 's/.*\[\(.*\)\].*/\1/' /sys/block/zram0/comp_algorithm), ${ZRAM_PERCENT} % de la mémoire)"
    else
        log "swap compressé (zram) impossible"
    fi
fi

log "disque de données"
mkdir -p /var/lib/origami
# Déjà monté par l'init quand le disque existe ; sinon premier démarrage : formatage puis montage.
if ! mountpoint -q /var/lib/origami; then
    if ! blkid /dev/vda 2>/dev/null | grep -q 'TYPE="ext4"'; then
        log "premier démarrage : formatage du disque"
        wait $NETWORK
        apk add --quiet --no-progress e2fsprogs || log "installation de e2fsprogs impossible"
        mkfs.ext4 -q -L origami /dev/vda || log "formatage impossible"
    fi
    mount -o noatime /dev/vda /var/lib/origami || log "montage du disque impossible"
fi
mkdir -p /var/lib/origami/docker /var/lib/origami/apk-cache /var/lib/docker
mount --bind /var/lib/origami/docker /var/lib/docker
rm -rf /etc/apk/cache && ln -s /var/lib/origami/apk-cache /etc/apk/cache

# Système complet : l'init l'a pris dans l'image squashfs du disque de données (voie rapide), ou
# seul le système de base est là et les paquets s'installent ici (depuis le cache apk du disque),
# puis l'image est construite en fond pour les démarrages suivants. Une autre liste de paquets
# ou une autre version d'Alpine (rootfs-stamp, calculé à la construction de l'invité) refait l'image.
STAMP=$(cat /etc/origami/rootfs-stamp 2>/dev/null)
if [ -f /.origami-image ]; then
    log "paquets déjà dans l'image $(cat /.origami-image)"
    BUILD_IMAGE=
else
    log "paquets"
    PACKAGES=$(cat /etc/origami/packages)
    # shellcheck disable=SC2086
    apk add --quiet --no-progress --no-network $PACKAGES 2>/dev/null \
        || { wait $NETWORK; apk add --quiet --no-progress $PACKAGES; } || log "installation des paquets impossible"
    BUILD_IMAGE=$STAMP
fi

HOME_PATH="$(param origami.home)"
if [ -n "$HOME_PATH" ]; then
    mkdir -p "$HOME_PATH"
    mount -t virtiofs home "$HOME_PATH" && log "dossier personnel monté sur $HOME_PATH" || log "partage virtiofs impossible"
fi

# Second disque : volumes copie-à-l'écriture d'Origami (sous-volumes btrfs, PRD §23.2).
# Formaté seulement s'il est vierge : un disque qui porte déjà un autre système n'est jamais effacé.
# Sans ce disque (moteur ancien), les volumes restent sur le disque principal, en ext4.
log "disque des volumes"
mkdir -p /var/lib/origami/volumes
if [ -b /dev/vdb ]; then
    wait $BTRFS_MODULE
    if ! command -v mkfs.btrfs >/dev/null; then
        apk add --quiet --no-progress --no-network btrfs-progs 2>/dev/null || apk add --quiet --no-progress btrfs-progs \
            || log "installation de btrfs-progs impossible"
    fi
    if ! blkid /dev/vdb 2>/dev/null | grep -q ' TYPE='; then
        log "premier démarrage : formatage du disque des volumes en btrfs"
        mkfs.btrfs -q -L origami-volumes /dev/vdb || log "formatage btrfs impossible"
    fi
    if blkid /dev/vdb 2>/dev/null | grep -q 'TYPE="btrfs"'; then
        mount -t btrfs -o noatime /dev/vdb /var/lib/origami/volumes || log "montage du disque des volumes impossible"
        chmod 700 /var/lib/origami/volumes
    else
        log "disque des volumes ignoré : il n'est pas en btrfs"
    fi
fi


wait $DOCKER_MODULES $NETWORK 2>/dev/null
# Comptage des octets par connexion : l'agent invité en tire les appels en direct entre services
# (traffic flows), que le schéma de l'app anime.
sysctl -q -w net.netfilter.nf_conntrack_acct=1 2>/dev/null || log "comptage des connexions indisponible"
log "prêt"

# Image du système pour les démarrages suivants, en fond et à basse priorité : Docker démarre sans
# l'attendre. Racine en mémoire seule (-one-file-system : ni disques, ni partages, ni /proc) ;
# configuration et outils d'Origami exclus, copiés depuis l'image invitée à chaque démarrage.
if [ -n "$BUILD_IMAGE" ] && command -v mksquashfs >/dev/null; then
    (
        IMAGE=/var/lib/origami/rootfs-$BUILD_IMAGE.sqfs
        rm -f /var/lib/origami/rootfs-*.sqfs /var/lib/origami/rootfs-*.tmp /var/lib/origami/packages-*.tar
        if (umask 077 && nice -n 10 mksquashfs / "$IMAGE.tmp" -one-file-system -comp lz4 -noappend -quiet \
                -e etc/origami usr/local/bin .origami .modloop >/dev/null 2>&1) \
            && chmod 600 "$IMAGE.tmp" && mv "$IMAGE.tmp" "$IMAGE"; then
            log "image du système prête ($BUILD_IMAGE) : les prochains démarrages l'utiliseront"
        else
            rm -f "$IMAGE.tmp"
            log "image du système impossible"
        fi
    ) &
fi

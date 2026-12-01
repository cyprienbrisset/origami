#!/bin/sh
# Origami — préparation du système invité : réseau, disque de données, paquets, partage.
log() { echo "origami[boot]: $*"; }

param() { tr ' ' '\n' < /etc/origami/cmdline | sed -n "s/^$1=//p" | tail -n 1; }

mount -t tmpfs -o mode=755 run /run
mount -t tmpfs tmpfs /tmp
mkdir -p /sys/fs/cgroup && mount -t cgroup2 cgroup2 /sys/fs/cgroup
mkdir -p /dev/pts /dev/shm && mount -t devpts devpts /dev/pts && mount -t tmpfs shm /dev/shm
hostname origami
echo origami > /etc/hostname

log "chargement des modules"
modprobe -a virtio_net virtio_blk ext4 overlay bridge br_netfilter veth tun \
    nf_nat nf_conntrack iptable_nat iptable_filter xt_MASQUERADE xt_conntrack xt_addrtype \
    vsock vmw_vsock_virtio_transport virtiofs 2>/dev/null

log "réseau"
ip link set lo up
ip link set eth0 up
udhcpc -i eth0 -q -n -t 20 -s /etc/origami/udhcpc.script || log "pas d'adresse DHCP"
sysctl -q -w net.ipv4.ip_forward=1

# Fusion des pages mémoire identiques entre conteneurs (KSM) : les processus semblables
# (même runtime, mêmes bibliothèques) ne paient leur mémoire commune qu'une fois.
if [ -d /sys/kernel/mm/ksm ]; then
    # Balayage modéré : quelques % d'un cœur au plus, pour ne pas vider la batterie.
    echo 200 > /sys/kernel/mm/ksm/pages_to_scan
    echo 100 > /sys/kernel/mm/ksm/sleep_millisecs
    echo 1 > /sys/kernel/mm/ksm/run
    log "fusion mémoire (KSM) active"
fi

log "disque de données"
mkdir -p /var/lib/origami
if ! blkid /dev/vda 2>/dev/null | grep -q 'TYPE="ext4"'; then
    log "premier démarrage : formatage du disque"
    apk add --quiet --no-progress e2fsprogs || log "installation de e2fsprogs impossible"
    mkfs.ext4 -q -L origami /dev/vda || log "formatage impossible"
fi
mount -o noatime /dev/vda /var/lib/origami || log "montage du disque impossible"
mkdir -p /var/lib/origami/docker /var/lib/origami/apk-cache /var/lib/docker
mount --bind /var/lib/origami/docker /var/lib/docker
rm -rf /etc/apk/cache && ln -s /var/lib/origami/apk-cache /etc/apk/cache

# Second disque : volumes copie-à-l'écriture d'Origami (sous-volumes btrfs, PRD §23.2).
# Formaté seulement s'il est vierge : un disque qui porte déjà un autre système n'est jamais effacé.
# Sans ce disque (moteur ancien), les volumes restent sur le disque principal, en ext4.
log "disque des volumes"
mkdir -p /var/lib/origami/volumes
if [ -b /dev/vdb ]; then
    modprobe btrfs 2>/dev/null || log "module btrfs indisponible"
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

log "paquets"
PACKAGES="docker socat e2fsprogs btrfs-progs iptables ip6tables ca-certificates"
apk add --quiet --no-progress --no-network $PACKAGES 2>/dev/null || apk add --quiet --no-progress $PACKAGES || log "installation des paquets impossible"

HOME_PATH="$(param origami.home)"
if [ -n "$HOME_PATH" ]; then
    mkdir -p "$HOME_PATH"
    mount -t virtiofs home "$HOME_PATH" && log "dossier personnel monté sur $HOME_PATH" || log "partage virtiofs impossible"
fi

log "prêt"

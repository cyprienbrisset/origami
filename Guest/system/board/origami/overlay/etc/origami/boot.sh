#!/bin/sh
# Origami — préparation du système invité : réseau, disques, mémoire, partage.
# Chaque étape porte le temps écoulé depuis le démarrage du noyau (secondes), pour mesurer le démarrage.
log() { echo "origami[boot]: [$(cut -d" " -f1 /proc/uptime) s] $*"; }

param() { tr ' ' '\n' < /etc/origami/cmdline | sed -n "s/^$1=//p" | tail -n 1; }
# Disque vierge : ses 4 premiers Mio sont nuls (image creuse neuve). Seul un disque vierge est formaté :
# un disque abîmé que blkid ne reconnaît plus garde ses autres structures et n'est jamais effacé.
blank() { [ -z "$(head -c 4194304 "$1" 2>/dev/null | tr -d '\000' | head -c 1)" ]; }

mount -t tmpfs -o mode=755 run /run
mount -t tmpfs tmpfs /tmp
mkdir -p /sys/fs/cgroup && mount -t cgroup2 cgroup2 /sys/fs/cgroup
mkdir -p /dev/pts /dev/shm && mount -t devpts devpts /dev/pts && mount -t tmpfs shm /dev/shm
hostname origami
echo origami > /etc/hostname

# Le réseau (DHCP) se configure en parallèle du reste. Tout ce qu'il faut est dans le noyau : aucun
# module à charger. Docker démarre (inittab) dès la fin de ce script.
( ip link set lo up
  ip link set eth0 up
  udhcpc -i eth0 -q -n -t 20 -s /etc/origami/udhcpc.script >/dev/null || log "pas d'adresse DHCP"
  sysctl -q -w net.ipv4.ip_forward=1
  log "réseau prêt" ) &
NETWORK=$!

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
if [ "$ZRAM_PERCENT" -gt 0 ] && [ -e /sys/block/zram0 ]; then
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
# Un disque qu'e2fsck n'a pas su réparer (verdict de l'init) n'est jamais monté ici.
if ! mountpoint -q /var/lib/origami && [ ! -e /etc/origami/data-disk-damaged ]; then
    # Formaté seulement s'il est vierge : un disque qui porte des données, même mal reconnues,
    # n'est jamais effacé.
    if [ -z "$(blkid /dev/vda 2>/dev/null)" ] && blank /dev/vda; then
        log "premier démarrage : formatage du disque"
        mkfs.ext4 -q -L origami /dev/vda || log "formatage impossible"
    fi
    mount -o noatime /dev/vda /var/lib/origami || log "montage du disque impossible"
fi
# Sans disque, Docker écrirait en mémoire : images et conteneurs sembleraient perdus, puis le seraient
# vraiment à l'arrêt. dockerd.sh refuse de démarrer tant que ce marqueur existe.
mkdir -p /run/origami
if mountpoint -q /var/lib/origami; then
    mkdir -p /var/lib/origami/docker /var/lib/docker
    mount --bind /var/lib/origami/docker /var/lib/docker
else
    log "ÉCHEC : disque de données non monté, Docker ne démarre pas (voir la console de la VM)"
    echo "disque de données" > /run/origami/disk-failed
fi
# Restes de l'ancien système invité (image et cache de paquets construits au premier démarrage).
rm -rf /var/lib/origami/rootfs-*.sqfs /var/lib/origami/rootfs-*.tmp /var/lib/origami/apk-cache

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
    if [ -z "$(blkid /dev/vdb 2>/dev/null)" ] && blank /dev/vdb; then
        log "premier démarrage : formatage du disque des volumes en btrfs"
        mkfs.btrfs -q -L origami-volumes /dev/vdb || log "formatage btrfs impossible"
    fi
    if blkid /dev/vdb 2>/dev/null | grep -q 'TYPE="btrfs"'; then
        if mount -t btrfs -o noatime /dev/vdb /var/lib/origami/volumes; then
            chmod 700 /var/lib/origami/volumes
        else
            # Les volumes seraient recréés vides sur le disque principal : on n'y touche pas.
            log "ÉCHEC : disque des volumes non monté, Docker ne démarre pas (voir la console de la VM)"
            echo "disque des volumes" > /run/origami/disk-failed
        fi
    elif blank /dev/vdb; then
        log "disque des volumes ignoré : formatage impossible"
    else
        # Illisible : les volumes seraient recréés vides sur le disque principal.
        log "ÉCHEC : disque des volumes illisible (pas en btrfs), Docker ne démarre pas (voir la console de la VM)"
        echo "disque des volumes" > /run/origami/disk-failed
    fi
fi


wait $NETWORK 2>/dev/null
# Comptage des octets par connexion : l'agent invité en tire les appels en direct entre services
# (traffic flows), que le schéma de l'app anime.
sysctl -q -w net.netfilter.nf_conntrack_acct=1 2>/dev/null || log "comptage des connexions indisponible"
log "prêt"

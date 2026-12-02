#!/bin/sh
# Construit le système invité du moteur Origami (noyau + image de démarrage).
#   ./scripts/build-guest.sh            → ~/.origami/guest/{vmlinuz,initramfs}
# Téléchargements vérifiés par SHA-256, mis en cache dans .vm/cache.
set -eu
cd "$(dirname "$0")/.."

ALPINE_BRANCH=v3.22
ALPINE_VERSION=3.22.8
case "$(uname -m)" in
    x86_64) ARCH=x86_64 ;;
    arm64)  ARCH=aarch64 ;;
    *) echo "Architecture non prise en charge : $(uname -m)" >&2; exit 1 ;;
esac
# Empreintes publiées dans latest-releases.yaml d'Alpine.
case "$ARCH" in
    x86_64)
        NETBOOT_SHA=04fb106812cebcc2afa5241d535654f4ac03a5e9d78a7c6586845f40ec4acd7a
        ROOTFS_SHA=2d7f46af9b7e86ad64ebeba3fe9b75b62dd5b259e708afb2ab21268f627696e5 ;;
    aarch64)
        NETBOOT_SHA="${NETBOOT_SHA:?renseigner l'empreinte aarch64}"
        ROOTFS_SHA="${ROOTFS_SHA:?renseigner l'empreinte aarch64}" ;;
esac

BASE="https://dl-cdn.alpinelinux.org/alpine/$ALPINE_BRANCH/releases/$ARCH"
CACHE=.vm/cache
WORK=.vm/build
OUT="${ORIGAMI_GUEST_DIR:-$HOME/.origami/guest}"
mkdir -p "$CACHE" "$OUT"
rm -rf "$WORK" && mkdir -p "$WORK/overlay/origami"

fetch() { # fichier empreinte
    if [ ! -f "$CACHE/$1" ] || ! echo "$2  $CACHE/$1" | shasum -a 256 -c - >/dev/null 2>&1; then
        echo "Téléchargement de $1"
        curl -fL --progress-bar -o "$CACHE/$1.part" "$BASE/$1"
        mv "$CACHE/$1.part" "$CACHE/$1"
    fi
    echo "$2  $CACHE/$1" | shasum -a 256 -c - >/dev/null || { echo "Empreinte invalide pour $1" >&2; exit 1; }
}

fetch "alpine-netboot-$ALPINE_VERSION-$ARCH.tar.gz" "$NETBOOT_SHA"
fetch "alpine-minirootfs-$ALPINE_VERSION-$ARCH.tar.gz" "$ROOTFS_SHA"

tar -xzf "$CACHE/alpine-netboot-$ALPINE_VERSION-$ARCH.tar.gz" -C "$WORK" boot/vmlinuz-virt boot/initramfs-virt boot/modloop-virt

# Surcouche ajoutée à l'initramfs Alpine : notre /init, le système de base, les modules et la configuration.
cp Guest/alpine/init "$WORK/overlay/init"
cp "$CACHE/alpine-minirootfs-$ALPINE_VERSION-$ARCH.tar.gz" "$WORK/overlay/origami/minirootfs.tar.gz"
cp "$WORK/boot/modloop-virt" "$WORK/overlay/origami/modloop.squashfs"
cp -R Guest/alpine/stage2 "$WORK/overlay/origami/stage2"
# Empreinte de l'image du système (construite dans l'invité au premier démarrage) : une autre
# version d'Alpine, une autre liste de paquets ou un autre format d'image la refait.
ROOTFS_FORMAT=1
printf '%s\n' "$( (echo "$ALPINE_VERSION $ARCH $ROOTFS_FORMAT"; cat Guest/alpine/stage2/etc/origami/packages) | shasum -a 256 | cut -c1-12)" \
    > "$WORK/overlay/origami/stage2/etc/origami/rootfs-stamp"

# Outils Go d'Origami (fusion mémoire KSM, runtime OCI, agent invité), compilés pour l'invité.
# btrfs-progs (volumes copie-à-l'écriture) est installé par boot.sh depuis les paquets Alpine,
# comme Docker, et gardé dans le cache apk du disque de données.
case "$ARCH" in x86_64) GOARCH=amd64 ;; aarch64) GOARCH=arm64 ;; esac
mkdir -p "$WORK/overlay/origami/stage2/usr/local/bin"
for tool in ksm-exec origami-runc guestd; do
    case "$tool" in ksm-exec) name=origami-ksm-exec ;; guestd) name=origami-guestd ;; *) name=$tool ;; esac
    ( cd "Guest/$tool" && GOOS=linux GOARCH=$GOARCH CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" \
        -o "../../$WORK/overlay/origami/stage2/usr/local/bin/$name" . )
done
chmod 755 "$WORK/overlay/init"

# Le noyau accepte plusieurs archives cpio concaténées : la nôtre, ajoutée en dernier, remplace /init.
# Non compressée : modloop et système de base le sont déjà, le noyau n'a qu'à la copier.
( cd "$WORK/overlay" && find . | cpio -o -H newc --quiet ) > "$WORK/overlay.cpio"
cat "$WORK/boot/initramfs-virt" "$WORK/overlay.cpio" > "$OUT/initramfs"
cp "$WORK/boot/vmlinuz-virt" "$OUT/vmlinuz"

echo "Système invité prêt dans $OUT :"
ls -lh "$OUT"

#!/bin/sh
# Dans le conteneur de construction : Buildroot (empreinte vérifiée), configuration Origami, images.
#   /external : arbre Buildroot externe (Guest/system), /stage : Docker et outils, /out : résultat.
set -eu
VERSION=2026.02.3
SHA256=5a59e7501b0b4ec52c41f4bfa79412320e0b37eae5f719605a258e8d0c6fc7fb
ARCH="$1"
cd /build
if [ ! -d "buildroot-$VERSION" ]; then
    curl -fsSL -o "buildroot-$VERSION.tar.xz" "https://buildroot.org/downloads/buildroot-$VERSION.tar.xz"
    echo "$SHA256  buildroot-$VERSION.tar.xz" | sha256sum -c -
    tar -xf "buildroot-$VERSION.tar.xz" && rm "buildroot-$VERSION.tar.xz"
fi
export ORIGAMI_STAGE=/stage BR2_DL_DIR=/build/dl
OUT="/build/out-$ARCH"
# --config-only : la configuration suffit au rapport de vulnérabilités (cve.sh) ; rien n'est construit
# ni nettoyé.
if [ "${2:-}" = "--config-only" ]; then
    exec make -C "buildroot-$VERSION" O="$OUT" BR2_EXTERNAL=/external "origami_${ARCH}_defconfig" >/dev/null
fi
# Buildroot ne voit pas les changements de fragments : BusyBox et le noyau sont reconstruits quand
# les leurs changent (empreinte gardée dans le dossier de sortie).
for package in busybox linux; do
    sum=$(cat /external/configs/*_defconfig /external/board/origami/$package*.fragment | sha256sum | cut -c1-16)
    if [ -d "$OUT" ] && [ "$(cat "$OUT/.origami-$package" 2>/dev/null)" != "$sum" ]; then
        make -C "buildroot-$VERSION" O="$OUT" BR2_EXTERNAL=/external "$package-dirclean" >/dev/null 2>&1 || true
    fi
    mkdir -p "$OUT" && echo "$sum" > "$OUT/.origami-$package.next"
done
make -C "buildroot-$VERSION" O="/build/out-$ARCH" BR2_EXTERNAL=/external "origami_${ARCH}_defconfig" >/dev/null
make -C "buildroot-$VERSION" O="$OUT" -j"$(nproc)"
for package in busybox linux; do mv "$OUT/.origami-$package.next" "$OUT/.origami-$package"; done
case "$ARCH" in x86_64) KERNEL=bzImage ;; *) KERNEL=Image ;; esac
cp "/build/out-$ARCH/images/$KERNEL" /out/vmlinuz
cp "/build/out-$ARCH/images/rootfs.squashfs" /out/rootfs.img

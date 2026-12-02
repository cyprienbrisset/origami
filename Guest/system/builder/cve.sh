#!/bin/sh
# Dans le conteneur de construction, après build.sh : vulnérabilités connues (base NVD) des paquets
# de l'image, d'après `make pkg-stats` de Buildroot. Rapport dans /out/cve.json et /out/cve.txt.
set -eu
VERSION=2026.02.3
ARCH="$1"
cd "/build/buildroot-$VERSION"
# pkg-stats lit la révision de Buildroot : un dépôt Git local suffit.
if [ ! -d .git ]; then
    git init -q && git add -A >/dev/null && git -c user.name=origami -c user.email=origami@localhost commit -qm "Buildroot $VERSION"
fi
make O="/build/out-$ARCH" BR2_DL_DIR=/build/dl pkg-stats >/build/pkg-stats.log 2>&1 || { tail -20 /build/pkg-stats.log; exit 1; }
cp "/build/out-$ARCH/pkg-stats.json" /out/cve.json
# Code de sortie du rapport conservé (une simple redirection vers tee le masquerait).
status=0
python3 /usr/local/bin/cve-report /out/cve.json >/out/cve.txt || status=$?
cat /out/cve.txt
exit "$status"

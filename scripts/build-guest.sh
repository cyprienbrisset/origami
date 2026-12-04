#!/bin/sh
# Construit le système invité du moteur Origami : noyau Linux LTS et système glibc minimal
# (Buildroot LTS), Docker en binaires statiques officiels, outils Go d'Origami.
#   ./scripts/build-guest.sh            → ~/.origami/guest/{vmlinuz,rootfs.img}
#   ORIGAMI_GUEST_CVE=1 ./scripts/build-guest.sh   → en plus, rapport de vulnérabilités (NVD) dans
#                                        .vm/result-<arch>/cve.{txt,json} ; échec sur une CVE non examinée
#   ORIGAMI_GUEST_CVE_ONLY=1             → le rapport seul, sans rien construire (il ne lit que la configuration)
#   ORIGAMI_GUEST_CACHE=<dossier>        → téléchargements et ccache dans ce dossier (cache de la CI)
# La construction tourne dans un conteneur Linux (DOCKER_HOST, par défaut le moteur Origami s'il
# tourne). Téléchargements vérifiés par SHA-256 ; dossiers de travail et cache dans un volume Docker.
set -eu
cd "$(dirname "$0")/.."

DOCKER_VERSION=28.5.2
# Kubernetes : k3s, canal stable (https://update.k3s.io/v1-release/channels).
K3S_VERSION=v1.37.2+k3s1
case "${ARCH:-$(uname -m)}" in
    x86_64) ARCH=x86_64 GOARCH=amd64 DOCKER_SHA=ea90cfd12e1eeb12aa1c971741adb8bd4ed88e2a574eaac13f5029a1dbc6300d
        K3S_ASSET=k3s K3S_SHA=265b3ee6a3198ef14033c63ef46cbb32370d83795199fb6d1b01f21575eddbda ;;
    arm64|aarch64) ARCH=aarch64 GOARCH=arm64 DOCKER_SHA=9e4f82996ab790724094475ebed33a736434bfe5d45231b676fef22ffb80044d
        K3S_ASSET=k3s-arm64 K3S_SHA=a779ccf1e5e2e33a62f5a29c2f1c0bbf99431e100579d4c10f0aa0742a6aa84b ;;
    *) echo "Architecture non prise en charge : $ARCH" >&2; exit 1 ;;
esac
OUT="${ORIGAMI_GUEST_DIR:-$HOME/.origami/guest}"
CACHE=.vm/cache
# Dossier partagé avec le conteneur : sous le dossier personnel, que le moteur Origami partage avec la VM.
STAGE="$PWD/.vm/stage-$ARCH"
RESULT="$PWD/.vm/result-$ARCH"
if [ -z "${DOCKER_HOST:-}" ] && [ -S "$HOME/.origami/run/docker.sock" ]; then
    export DOCKER_HOST="unix://$HOME/.origami/run/docker.sock"
fi
mkdir -p "$CACHE" "$OUT"
rm -rf "$STAGE" "$RESULT" && mkdir -p "$STAGE/bin" "$RESULT" && chmod 777 "$RESULT"
# Volume de travail ; avec ORIGAMI_GUEST_CACHE, téléchargements et ccache sont pris dans un dossier de l'hôte.
set -- -v origami-guest-build:/build -v "$PWD/Guest/system:/external:ro" -v "$RESULT:/out"
if [ -n "${ORIGAMI_GUEST_CACHE:-}" ]; then
    mkdir -p "$ORIGAMI_GUEST_CACHE/dl" "$ORIGAMI_GUEST_CACHE/ccache"
    # Toute l'arborescence : un cache restauré par la CI appartient à l'utilisateur de l'hôte, et le
    # conteneur (uid 1000) doit écrire dans ses sous-dossiers (sinon ccache échoue, et avec lui le compilateur).
    chmod -R a+rwX "$ORIGAMI_GUEST_CACHE/dl" "$ORIGAMI_GUEST_CACHE/ccache"
    set -- "$@" -v "$ORIGAMI_GUEST_CACHE/dl:/build/dl" -v "$ORIGAMI_GUEST_CACHE/ccache:/build/ccache"
    # Le dépôt Git de la base NVD restauré appartient lui aussi à l'utilisateur de l'hôte : Git refuse
    # d'y travailler (« dubious ownership ») sans cette exception, propre au conteneur.
    set -- "$@" -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*'
fi
docker build -q -t origami/guest-builder Guest/system/builder >/dev/null
cve() {
    docker run --rm "$@" -v "$PWD/Guest/system/builder/cve.sh:/usr/local/bin/cve:ro" \
        -v "$PWD/Guest/system/builder/cve-report.py:/usr/local/bin/cve-report:ro" \
        origami/guest-builder cve "$ARCH"
}
if [ "${ORIGAMI_GUEST_CVE_ONLY:-0}" = 1 ]; then
    docker run --rm "$@" -v "$PWD/Guest/system/builder/build.sh:/usr/local/bin/build-guest:ro" \
        origami/guest-builder build-guest "$ARCH" --config-only
    cve "$@"
    exit
fi

tarball="$CACHE/docker-$DOCKER_VERSION-$ARCH.tgz"
if [ ! -f "$tarball" ] || ! echo "$DOCKER_SHA  $tarball" | shasum -a 256 -c - >/dev/null 2>&1; then
    echo "Téléchargement de Docker $DOCKER_VERSION ($ARCH)"
    curl -fL --progress-bar -o "$tarball.part" "https://download.docker.com/linux/static/stable/$ARCH/docker-$DOCKER_VERSION.tgz"
    mv "$tarball.part" "$tarball"
fi
echo "$DOCKER_SHA  $tarball" | shasum -a 256 -c - >/dev/null || { echo "Empreinte invalide pour $tarball" >&2; exit 1; }
cp "$tarball" "$STAGE/docker.tgz"

k3s="$CACHE/k3s-$K3S_VERSION-$ARCH"
if [ ! -f "$k3s" ] || ! echo "$K3S_SHA  $k3s" | shasum -a 256 -c - >/dev/null 2>&1; then
    echo "Téléchargement de k3s $K3S_VERSION ($ARCH)"
    curl -fL --progress-bar -o "$k3s.part" "https://github.com/k3s-io/k3s/releases/download/$(echo "$K3S_VERSION" | sed 's/+/%2B/')/$K3S_ASSET"
    mv "$k3s.part" "$k3s"
fi
echo "$K3S_SHA  $k3s" | shasum -a 256 -c - >/dev/null || { echo "Empreinte invalide pour $k3s" >&2; exit 1; }
cp "$k3s" "$STAGE/bin/k3s" && chmod 755 "$STAGE/bin/k3s"

# Outils Go d'Origami (fusion mémoire KSM, runtime OCI, agent invité), compilés pour l'invité.
for tool in ksm-exec origami-runc guestd; do
    case "$tool" in ksm-exec) name=origami-ksm-exec ;; guestd) name=origami-guestd ;; *) name=$tool ;; esac
    ( cd "Guest/$tool" && GOOS=linux GOARCH=$GOARCH CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$STAGE/bin/$name" . )
done
# Version du système : contenu de l'arbre Buildroot, des outils et de Docker.
VERSION=$( (find Guest/system Guest/ksm-exec Guest/origami-runc Guest/guestd -type f ! -path '*/.*' | LC_ALL=C sort | xargs shasum -a 256; echo "$DOCKER_SHA") \
    | shasum -a 256 | cut -c1-12)
VERSION=$(echo "$VERSION $K3S_SHA" | shasum -a 256 | cut -c1-12)
echo "$VERSION" > "$STAGE/version"

docker run --rm "$@" -v "$STAGE:/stage:ro" -v "$PWD/Guest/system/builder/build.sh:/usr/local/bin/build-guest:ro" \
    origami/guest-builder build-guest "$ARCH"
if [ "${ORIGAMI_GUEST_CVE:-0}" = 1 ]; then cve "$@"; fi

cp "$RESULT/vmlinuz" "$OUT/vmlinuz.tmp" && mv "$OUT/vmlinuz.tmp" "$OUT/vmlinuz"
cp "$RESULT/rootfs.img" "$OUT/rootfs.img.tmp" && mv "$OUT/rootfs.img.tmp" "$OUT/rootfs.img"
echo "$VERSION" > "$OUT/version"
rm -f "$OUT/initramfs"
echo "Système invité $VERSION prêt dans $OUT :"
ls -lh "$OUT"

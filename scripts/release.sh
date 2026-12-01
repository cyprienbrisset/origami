#!/bin/sh
# Construit une version distribuable d'Origami : build/release/Origami-<version>.dmg et .zip.
#
#   ./scripts/release.sh [version]          version par défaut : OrigamiVersion.current
#   CONFIG=debug ./scripts/release.sh       sans optimisation (plus rapide à construire)
#
# L'application embarque :
#   - Contents/MacOS/Origami         l'app ;
#   - Contents/MacOS/origami-engine  le moteur (entitlement de virtualisation) ;
#   - Contents/Helpers/origami       la CLI (menu Origami › Installer la commande origami…) ;
#   - Contents/Resources/guest       le système invité (noyau + image de démarrage), installé par le
#                                    moteur dans ~/.origami/guest au premier démarrage.
# Signature ad hoc : sur un autre Mac, ouvrir l'app par clic droit › Ouvrir la première fois (ou
# xattr -dr com.apple.quarantine /Applications/Origami.app). Une signature Developer ID et la
# notarisation demandent un compte Apple Developer (SIGN_IDENTITY=… pour signer avec).
set -eu
cd "$(dirname "$0")/.."

VERSION=${1:-$(sed -n 's/.*current = "\(.*\)"/\1/p' Packages/OrigamiCore/Sources/OrigamiVersion.swift)}
CONFIG=${CONFIG:-release}
OUT=build/release
GUEST=${ORIGAMI_GUEST_DIR:-$HOME/.origami/guest}

[ -f "$GUEST/vmlinuz" ] && [ -f "$GUEST/initramfs" ] \
    || { echo "Système invité absent ($GUEST) : lancez d'abord ./scripts/build-guest.sh" >&2; exit 1; }

./scripts/bundle-app.sh "$CONFIG" >/dev/null
APP=build/Origami.app

# Numéro de version dans Info.plist (sans le « v » d'un tag).
SHORT=$(echo "$VERSION" | sed 's/^v//')
plutil -replace CFBundleShortVersionString -string "$SHORT" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"

if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --sign "$SIGN_IDENTITY" --entitlements scripts/origami-engine.entitlements \
        "$APP/Contents/MacOS/origami-engine"
    codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP/Contents/Helpers/origami"
    codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP"
else
    codesign --force --sign - "$APP"
fi

# Contrôles : signature valide, moteur avec l'entitlement de virtualisation, invité et CLI présents.
codesign --verify --deep --strict "$APP"
codesign -d --entitlements - "$APP/Contents/MacOS/origami-engine" 2>&1 | grep -q com.apple.security.virtualization
[ -x "$APP/Contents/Helpers/origami" ] && [ -f "$APP/Contents/Resources/guest/initramfs" ]
# L'exécutable de l'app est bien l'app (et non la CLI, homonyme à la casse près).
[ "$(shasum "$APP/Contents/MacOS/Origami" | cut -c1-40)" != "$(shasum "$APP/Contents/Helpers/origami" | cut -c1-40)" ] \
    || { echo "Contents/MacOS/Origami est la CLI : bundle invalide" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/dmg"
ditto -c -k --keepParent "$APP" "$OUT/Origami-$SHORT.zip"
cp -R "$APP" "$OUT/dmg/"
ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -quiet -volname "Origami $SHORT" -srcfolder "$OUT/dmg" -ov -format UDZO "$OUT/Origami-$SHORT.dmg"
rm -rf "$OUT/dmg"
(cd "$OUT" && shasum -a 256 "Origami-$SHORT.dmg" "Origami-$SHORT.zip" > SHA256SUMS)
ls -lh "$OUT"

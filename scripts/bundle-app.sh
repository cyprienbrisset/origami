#!/bin/sh
# Construit Origami.app (signature ad hoc) sans Xcode : build/Origami.app
set -e
cd "$(dirname "$0")/.."
# debug par défaut (compilation rapide) ; scripts/release.sh construit en release.
CONFIG=${1:-debug}
swift build -c "$CONFIG" --product OrigamiApp
swift build -c "$CONFIG" --product origami-engine
swift build -c "$CONFIG" --product origami
APP=build/Origami.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/$CONFIG/OrigamiApp" "$APP/Contents/MacOS/Origami"
# CLI embarquée : « Installer la commande origami… » (menu Origami) la relie dans le PATH.
# Dans Helpers et non MacOS : le système de fichiers ignore la casse, « origami » y écraserait « Origami ».
mkdir -p "$APP/Contents/Helpers"
cp ".build/$CONFIG/origami" "$APP/Contents/Helpers/origami"
codesign --force --sign - "$APP/Contents/Helpers/origami"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Origami</string>
    <key>CFBundleIdentifier</key><string>dev.origami.app</string>
    <key>CFBundleName</key><string>Origami</string>
    <key>CFBundleDisplayName</key><string>Origami</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleDevelopmentRegion</key><string>fr</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# Système invité (noyau et image système, scripts/build-guest.sh) embarqué : le moteur l'installe
# dans ~/.origami/guest au premier démarrage, ou le met à jour s'il a changé.
GUEST=${ORIGAMI_GUEST_DIR:-$HOME/.origami/guest}
if [ -f "$GUEST/vmlinuz" ] && [ -f "$GUEST/rootfs.img" ]; then
    rm -rf "$APP/Contents/Resources/guest" && mkdir -p "$APP/Contents/Resources/guest"
    cp "$GUEST/vmlinuz" "$GUEST/rootfs.img" "$APP/Contents/Resources/guest/"
else
    echo "Attention : système invité absent ($GUEST) : l'application ne l'embarque pas (scripts/build-guest.sh)." >&2
fi
# Le moteur est embarqué dans l'application et signé avec l'entitlement de virtualisation,
# avant la signature de l'application elle-même.
cp ".build/$CONFIG/origami-engine" "$APP/Contents/MacOS/origami-engine"
codesign --force --sign - --entitlements scripts/origami-engine.entitlements "$APP/Contents/MacOS/origami-engine"
codesign --force --sign - "$APP"
echo "$APP"

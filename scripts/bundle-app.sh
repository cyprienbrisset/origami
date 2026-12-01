#!/bin/sh
# Construit Origami.app (signature ad hoc) sans Xcode : build/Origami.app
set -e
cd "$(dirname "$0")/.."
# Le mode release bloque actuellement le compilateur (Swift 6.3, CLT) : debug par défaut.
CONFIG=${1:-debug}
swift build -c "$CONFIG" --product OrigamiApp
swift build -c "$CONFIG" --product origami-engine
APP=build/Origami.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/$CONFIG/OrigamiApp" "$APP/Contents/MacOS/Origami"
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
# Le moteur est embarqué dans l'application et signé avec l'entitlement de virtualisation,
# avant la signature de l'application elle-même.
cp ".build/$CONFIG/origami-engine" "$APP/Contents/MacOS/origami-engine"
codesign --force --sign - --entitlements scripts/origami-engine.entitlements "$APP/Contents/MacOS/origami-engine"
codesign --force --sign - "$APP"
echo "$APP"

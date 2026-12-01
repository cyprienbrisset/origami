#!/bin/sh
# Compile origami-engine et le signe (ad hoc) avec l'entitlement de virtualisation.
set -eu
cd "$(dirname "$0")/.."
CONFIG=${1:-debug}
swift build -c "$CONFIG" --product origami-engine
codesign --force --sign - --entitlements scripts/origami-engine.entitlements ".build/$CONFIG/origami-engine"
echo ".build/$CONFIG/origami-engine"

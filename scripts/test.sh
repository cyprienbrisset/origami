#!/bin/sh
# Lance `swift test`. Sans Xcode (Command Line Tools seules), le framework
# Swift Testing n'est pas dans les chemins par défaut : on les ajoute.
set -e
CLT=/Library/Developer/CommandLineTools/Library/Developer
if xcode-select -p | grep -q CommandLineTools; then
    exec swift test \
        -Xswiftc -F -Xswiftc "$CLT/Frameworks" \
        -Xlinker -F -Xlinker "$CLT/Frameworks" \
        -Xlinker -rpath -Xlinker "$CLT/Frameworks" \
        -Xlinker -rpath -Xlinker "$CLT/usr/lib" \
        "$@"
fi
exec swift test "$@"

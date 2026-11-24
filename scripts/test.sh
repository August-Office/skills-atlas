#!/bin/bash
# Runs the AtlasCore tests. Works with full Xcode or with Command Line Tools alone.
#
# Some Command Line Tools releases ship Testing.framework without the _Testing_Foundation
# module, so `import Testing` fails with "no such module '_Testing_Foundation'". When Xcode
# isn't selected, point the compiler at the CLT frameworks and skip that cross-import overlay.
set -euo pipefail
cd "$(dirname "$0")/.."

developer="$(xcode-select -p)"
if [[ "$developer" == *CommandLineTools* ]]; then
    frameworks="$developer/Library/Developer/Frameworks"
    exec swift test \
        -Xswiftc -F"$frameworks" \
        -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
        -Xlinker -F"$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
        "$@"
fi
exec swift test "$@"

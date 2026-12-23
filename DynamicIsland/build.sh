#!/bin/zsh
# Compile l'app, la signe localement et la lance (./build.sh --no-run pour seulement compiler).
set -e
cd "${0:A:h}"
# Avec un certificat à ce nom, macOS garde les autorisations d'une version à l'autre. Sinon, signature simple.
SIGN="Mes apps Mac (local)"
security find-certificate -c "$SIGN" >/dev/null 2>&1 || SIGN="-"
APP="build/Dynamic Island.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -swift-version 5 -target arm64-apple-macos15.0 -parse-as-library Sources/*.swift -o "$APP/Contents/MacOS/DynamicIsland"
# arm64e : architecture du perl de macOS, qui charge cette bibliothèque.
clang -arch arm64e -arch arm64 -mmacosx-version-min=15.0 -dynamiclib -fobjc-arc -framework Foundation Helper/artwork.m -o "$APP/Contents/Frameworks/artwork.dylib"
codesign --force --sign "$SIGN" "$APP/Contents/Frameworks/artwork.dylib"
codesign --force --sign "$SIGN" "$APP"
[[ "$1" == "--no-run" ]] && exit 0
pkill -x DynamicIsland || true
sleep 0.5
# La version lancée au démarrage du Mac est celle du dossier Applications.
mkdir -p "$HOME/Applications"
ditto "$APP" "$HOME/Applications/Dynamic Island.app"
open "$HOME/Applications/Dynamic Island.app"

#!/bin/zsh
# Compile et lance Mon Dock (./build.sh --no-run pour seulement compiler).
set -e
cd "${0:A:h}"
# Avec un certificat à ce nom, macOS garde les autorisations d'une version à l'autre. Sinon, signature simple.
SIGN="Mes apps Mac (local)"
security find-certificate -c "$SIGN" >/dev/null 2>&1 || SIGN="-"
APP="build/Mon Dock.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp retablir.sh "$APP/Contents/Resources/"
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library Sources/*.swift -o "$APP/Contents/MacOS/MonDock"
codesign --force --sign "$SIGN" "$APP"
[[ "$1" == "--no-run" ]] && exit 0
pkill -x MonDock || true
sleep 2
# La version lancée au démarrage du Mac est celle du dossier Applications.
mkdir -p "$HOME/Applications"
ditto "$APP" "$HOME/Applications/Mon Dock.app"
open "$HOME/Applications/Mon Dock.app"

#!/bin/zsh
# Empacota build/LDAP Directory Studio.app em dist/: .dmg (com atalho para Aplicativos) e .zip,
# cada um com seu .sha256.   Uso: ./scripts/package.sh v0.2.0
set -euo pipefail
cd "$(dirname "$0")/.."

TAG=${1:?Uso: $0 <tag>}
APP="build/LDAP Directory Studio.app"
[[ -d "$APP" ]] || { echo "Gere o app antes: UNIVERSAL=1 ./scripts/build-app.sh" >&2; exit 1; }
NAME="LDAP-Directory-Studio-$TAG-macOS"
mkdir -p dist
rm -f "dist/$NAME.dmg" "dist/$NAME.dmg.sha256" "dist/$NAME.zip" "dist/$NAME.zip.sha256"

# DMG: o app e um atalho para /Applications, para instalar arrastando.
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/LDAP Directory Studio.app"
ln -s /Applications "$STAGE/Aplicativos"
hdiutil create -quiet -volname "LDAP Directory Studio" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "dist/$NAME.dmg"

# ZIP
ditto -c -k --keepParent "$APP" "dist/$NAME.zip"

cd dist
shasum -a 256 "$NAME.dmg" > "$NAME.dmg.sha256"
shasum -a 256 "$NAME.zip" > "$NAME.zip.sha256"
ls -lh "$NAME".*

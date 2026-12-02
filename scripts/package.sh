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

# DMG: o app, um atalho para /Applications e o fundo (Resources/dmg-background.tiff, 660x400 pt),
# com a janela pronta (ícones de 128 pt nas posições do desenho do fundo; ver scripts/dmg-dsstore.py).
VOL="LDAP Directory Studio"
STAGE=$(mktemp -d)
RW="$STAGE.rw.dmg"
trap 'hdiutil detach -quiet "/Volumes/$VOL" 2>/dev/null || true; rm -rf "$STAGE" "$RW"' EXIT
ditto "$APP" "$STAGE/LDAP Directory Studio.app"
ln -s /Applications "$STAGE/Aplicativos"
mkdir "$STAGE/.background"
cp Resources/dmg-background.tiff "$STAGE/.background/background.tiff"

hdiutil detach -quiet "/Volumes/$VOL" 2>/dev/null || true
hdiutil create -quiet -volname "$VOL" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$RW"

# Layout da janela gravado direto no .DS_Store (sem automatizar o Finder).
python3 scripts/dmg-dsstore.py "/Volumes/$VOL"
rm -rf "/Volumes/$VOL/.fseventsd"
sync
hdiutil detach -quiet "/Volumes/$VOL"
hdiutil convert -quiet "$RW" -format UDZO -imagekey zlib-level=9 -o "dist/$NAME.dmg"

# ZIP
ditto -c -k --keepParent "$APP" "dist/$NAME.zip"

cd dist
shasum -a 256 "$NAME.dmg" > "$NAME.dmg.sha256"
shasum -a 256 "$NAME.zip" > "$NAME.zip.sha256"
ls -lh "$NAME".*

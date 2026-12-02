#!/bin/zsh
# Gera build/LDAP Directory Studio.app (release, assinatura ad-hoc).
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=${CONFIG:-release}
APP="build/LDAP Directory Studio.app"
VERSION=${VERSION:-0.1.0}            # CFBundleShortVersionString (só números: 0.1.0)
BUILD_NUMBER=${BUILD_NUMBER:-$VERSION} # CFBundleVersion
RELEASE_TAG=${RELEASE_TAG:-}           # tag da release (ex.: v0.1.2-beta); vazia em builds de desenvolvimento,
                                       # que não verificam atualizações ao abrir
# UNIVERSAL=1 gera um binário para Apple Silicon e Intel (arm64 + x86_64).
ARCH_FLAGS=()
[[ "${UNIVERSAL:-0}" == "1" ]] && ARCH_FLAGS=(--arch arm64 --arch x86_64)

swift build -c "$CONFIG" --product LDAPStudio "${ARCH_FLAGS[@]}"
BIN="$(swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" --show-bin-path)/LDAPStudio"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LDAPStudio"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>LDAP Directory Studio</string>
  <key>CFBundleDisplayName</key><string>LDAP Directory Studio</string>
  <key>CFBundleIdentifier</key><string>local.ldapstudio.app</string>
  <key>CFBundleExecutable</key><string>LDAPStudio</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>LDAPStudioReleaseTag</key><string>${RELEASE_TAG}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>pt-BR</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Conexões LDAP</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.json</string><string>public.xml</string><string>public.zip-archive</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Assinatura: ad-hoc por padrão. Com uma identidade estável (ex.: CODESIGN_IDENTITY="Apple Development: …"
# ou um certificado autoassinado de assinatura de código), o "Sempre permitir" do Keychain deixa de
# ser pedido de novo a cada build.
codesign --force --deep --sign "${CODESIGN_IDENTITY:--}" "$APP"
echo "OK: $APP"

#!/bin/zsh
# Publica uma nova versão no GitHub: testa, gera o .app universal, empacota, cria a tag e a release.
#
#   ./scripts/release.sh v0.2.0            # versão final
#   ./scripts/release.sh v0.2.0-beta       # pré-release (qualquer sufixo depois de "-")
#   DRAFT=1 ./scripts/release.sh v0.2.0    # cria a release como rascunho, para revisar antes
#
# Notas da versão: docs/releases/<tag>.md, se existir; senão, os commits desde a tag anterior.
set -euo pipefail
cd "$(dirname "$0")/.."

TAG=${1:-}
if [[ ! "$TAG" =~ '^v[0-9]+\.[0-9]+(\.[0-9]+)?(-[0-9A-Za-z.]+)?$' ]]; then
  echo "Uso: $0 vX.Y[.Z][-sufixo]   (ex.: v0.2.0, v1.0.0-rc.1)" >&2; exit 1
fi

# 1. Estado do repositório
[[ -z "$(git status --porcelain)" ]] || { echo "Há alterações não commitadas." >&2; exit 1; }
[[ "$(git branch --show-current)" == "main" ]] || { echo "Faça a release a partir da branch main." >&2; exit 1; }
git fetch -q origin --tags
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "main local difere de origin/main (faça push/pull)." >&2; exit 1; }
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then echo "A tag $TAG já existe." >&2; exit 1; fi

# 2. Testes unitários
./scripts/test.sh

# 3. Build universal com a versão no Info.plist (o bundle só aceita números: v0.1-beta -> 0.1.0)
NUM=${TAG#v}; NUM=${NUM%%-*}
[[ "$NUM" == *.*.* ]] || NUM="$NUM.0"
UNIVERSAL=1 VERSION="$NUM" BUILD_NUMBER="$(git rev-list --count HEAD)" ./scripts/build-app.sh

# 4. Pacote + checksum
mkdir -p dist
ZIP="dist/LDAP-Directory-Studio-$TAG-macOS.zip"
rm -f "$ZIP" "$ZIP.sha256"
ditto -c -k --keepParent "build/LDAP Directory Studio.app" "$ZIP"
(cd dist && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")

# 5. Notas
NOTES=$(mktemp)
if [[ -f "docs/releases/$TAG.md" ]]; then
  cp "docs/releases/$TAG.md" "$NOTES"
else
  PREV=$(git describe --tags --abbrev=0 2>/dev/null || true)
  { echo "## Mudanças"; echo; git log --no-merges --format='- %s' ${PREV:+$PREV..}HEAD; } > "$NOTES"
fi

# 6. Tag anotada + release
git tag -a "$TAG" -m "LDAP Directory Studio $TAG"
git push origin "$TAG"
FLAGS=(--title "LDAP Directory Studio $TAG" --notes-file "$NOTES" --verify-tag)
[[ "$TAG" == *-* ]] && FLAGS+=(--prerelease)
[[ "${DRAFT:-0}" == "1" ]] && FLAGS+=(--draft)
gh release create "$TAG" "$ZIP" "$ZIP.sha256" "${FLAGS[@]}"
rm -f "$NOTES"
echo "Publicado: $(gh release view "$TAG" --json url --jq .url)"

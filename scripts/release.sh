#!/bin/zsh
# Inicia uma nova versão: confere o repositório, roda os testes, cria e envia a tag.
# O GitHub Actions (.github/workflows/release.yml) gera os pacotes e cria a release como RASCUNHO;
# revise-a no GitHub e publique. Só depois de publicada ela aparece para o atualizador do app.
#
#   ./scripts/release.sh v0.2.0            # versão final
#   ./scripts/release.sh v0.2.0-beta       # pré-release (qualquer sufixo depois de "-")
#
# Para testar o empacotamento sem publicar nada: UNIVERSAL=1 ./scripts/build-app.sh && ./scripts/package.sh teste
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
[[ -f "docs/releases/$TAG.md" ]] || echo "Aviso: sem docs/releases/$TAG.md — as notas serão os commits desde a tag anterior."

# 2. Testes unitários
./scripts/test.sh

# 3. Tag anotada
git tag -a "$TAG" -m "LDAP Directory Studio $TAG"

# 4. Envio: dispara o workflow de release
git push origin "$TAG"
echo
echo "Tag $TAG enviada. O GitHub Actions vai gerar os pacotes e criar a release como rascunho."
sleep 5
gh run list --workflow release.yml --limit 1 --json url --jq '"Acompanhe: " + .[0].url' 2>/dev/null || true
echo "Depois: revise o rascunho em $(gh repo view --json url --jq .url)/releases e clique em Publish."

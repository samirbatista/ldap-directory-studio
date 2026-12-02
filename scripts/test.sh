#!/bin/zsh
# Compila e roda os testes. Repassa argumentos ao `swift test` (ex.: --filter SASL).
#
# Contorna um bug intermitente do build system padrão (SwiftBuild) com o Command Line Tools:
# às vezes o plugin TestingMacros fica de fora do "-load-resolved-plugin" e a compilação dos
# testes falha com "plugin for module 'TestingMacros' not found". Recompilar resolve.
set -uo pipefail
cd "$(dirname "$0")/.."

LOG=$(mktemp -t ldapstudio-build)
trap 'rm -f "$LOG"' EXIT
for attempt in {1..6}; do
  if swift build --build-tests >"$LOG" 2>&1; then
    break
  fi
  if grep -q "plugin for module 'TestingMacros' not found" "$LOG"; then
    echo "(build dos testes: plugin TestingMacros não carregado, tentativa $attempt — recompilando)" >&2
    touch Tests/LDAPKitTests/*.swift Tests/LDAPCoreTests/*.swift
    continue
  fi
  cat "$LOG" >&2
  exit 1
done
grep -q "plugin for module 'TestingMacros' not found" "$LOG" && { cat "$LOG" >&2; exit 1; }

exec swift test --skip-build "$@"

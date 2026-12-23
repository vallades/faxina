#!/usr/bin/env bash
# Aplica as configurações do repositório no GitHub. Pode ser rodado mais de uma vez.
# A proteção da main e os recursos de segurança só entram quando o repositório é público.
set -euo pipefail

repo="${1:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
raiz="$(cd "$(dirname "$0")/.." && pwd)"

echo "Configurando $repo"

gh repo edit "$repo" \
  --description "Limpeza e cuidado do Mac, de código aberto. Nada é apagado sem confirmação." \
  --add-topic macos --add-topic swift --add-topic cleanup --add-topic disk-space \
  --enable-issues --enable-discussions --delete-branch-on-merge \
  --enable-squash-merge --enable-merge-commit=false --enable-rebase-merge=false

gh label create regra --repo "$repo" --color 0E8A16 --description "Regra de limpeza" --force
gh label create segurança --repo "$repo" --color B60205 --description "Proteções e ações sobre o disco" --force
gh label create roadmap --repo "$repo" --color 5319E7 --description "Item do roadmap" --force

visibilidade="$(gh repo view "$repo" --json visibility -q .visibility)"
if [ "$visibilidade" != "PUBLIC" ]; then
  echo "Repositório ainda é $visibilidade. Rode de novo depois de torná-lo público."
  exit 0
fi

id="$(gh api "repos/$repo/rulesets" -q '.[] | select(.name == "main protegida") | .id')"
if [ -n "$id" ]; then
  gh api -X PUT "repos/$repo/rulesets/$id" --input "$raiz/.github/rulesets/main.json" >/dev/null
else
  gh api -X POST "repos/$repo/rulesets" --input "$raiz/.github/rulesets/main.json" >/dev/null
fi

gh api -X PUT "repos/$repo/private-vulnerability-reporting" >/dev/null
gh api -X PUT "repos/$repo/vulnerability-alerts" >/dev/null
gh api -X PATCH "repos/$repo" \
  -f 'security_and_analysis[secret_scanning][status]=enabled' \
  -f 'security_and_analysis[secret_scanning_push_protection][status]=enabled' >/dev/null

echo "Proteção da main e recursos de segurança ativados."

#!/bin/bash
# Installiert graphify (falls fehlend) und baut den Code-Graph (falls fehlend). Nur in Cloud-Sessions.
set -euo pipefail

if [ "${CLAUDE_CODE_REMOTE:-}" != "true" ]; then
  exit 0
fi

cd "${CLAUDE_PROJECT_DIR:-.}"
export PATH="$HOME/.local/bin:$PATH"

if ! command -v uv >/dev/null 2>&1; then
  python3 -m pip install --quiet uv
fi

if ! command -v graphify >/dev/null 2>&1; then
  uv tool install graphifyy
fi

# Graph nur bauen, wenn noch keiner existiert (AST-only, lokal, kein LLM)
if [ ! -s graphify-out/graph.json ]; then
  graphify update .
fi

# graphify in allen weiteren Shells der Session verfuegbar machen
if [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$CLAUDE_ENV_FILE"
fi

#!/usr/bin/env bash
# PostToolUse hook (Edit|Write): format a Solidity file right after it is written, so diffs stay clean.
set -uo pipefail
export PATH="$HOME/.foundry/bin:$HOME/.local/bin:$PATH"

file="$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("tool_input", {}).get("file_path", ""))')"
case "$file" in
  *.sol) forge fmt "$file" >/dev/null 2>&1 || true ;;
esac
exit 0

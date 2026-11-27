#!/usr/bin/env bash
# PostToolUse hook (Edit|Write): reject em-dashes and en-dashes in the edited file (CLAUDE.md rule 7).
# Exit 2 shows stderr to Claude, which then fixes the file. Portable: uses python3, not grep -P.
set -uo pipefail

file="$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("tool_input", {}).get("file_path", ""))')"
if [ -z "$file" ] || [ ! -f "$file" ]; then
  exit 0
fi

python3 - "$file" <<'PY'
import sys

path = sys.argv[1]
bad = []
with open(path, encoding="utf-8", errors="replace") as handle:
    for number, line in enumerate(handle, 1):
        if chr(0x2013) in line or chr(0x2014) in line:
            bad.append(f"  line {number}: {line.rstrip()[:120]}")
if bad:
    print(f"Dash rule: {path} contains em-dashes or en-dashes. Replace each with a comma, colon, period or the word 'to'.", file=sys.stderr)
    print("\n".join(bad[:20]), file=sys.stderr)
    sys.exit(2)
PY

#!/usr/bin/env bash
# Stop hook: keep Claude working while uncommitted Solidity changes fail the fast gate (`make gate`).
# Exit 2 prevents the stop and feeds the failure back to Claude. After three consecutive failed
# attempts it lets Claude stop, so a stuck build surfaces to Jay instead of looping.
set -uo pipefail
export PATH="$HOME/.foundry/bin:$HOME/.local/bin:$PATH"

cat >/dev/null   # consume the hook input; this hook needs none of it
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
state=".claude/.gate-blocks"

# Nothing to gate if no Solidity file differs from HEAD.
if ! git status --porcelain -- '*.sol' 2>/dev/null | grep -q .; then
  rm -f "$state"
  exit 0
fi

if out="$(make gate 2>&1)"; then
  rm -f "$state"
  exit 0
fi

count="$(cat "$state" 2>/dev/null || echo 0)"
count=$((count + 1))
echo "$count" > "$state"
if [ "$count" -gt 3 ]; then
  rm -f "$state"
  exit 0
fi

echo "Fast gate failed (make gate), attempt $count of 3. Fix it before stopping. Last lines:" >&2
printf '%s\n' "$out" | tail -n 40 >&2
exit 2

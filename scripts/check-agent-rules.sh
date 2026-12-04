#!/bin/zsh
# Fast checks for rules that used to live only in agent-facing prose.
# Usage: scripts/check-agent-rules.sh
# Exit: 0 when every check passes, 1 otherwise.
set -u
REPO=${0:A:h:h}
cd "$REPO" || exit 1
FAILED=0

# Views must not crash on a bad cast or a failed try.
if grep -rnE '\btry!|\bas!' SkillsManager/Views; then
  print -u2 "check-agent-rules: remove try! / as! from SkillsManager/Views"
  FAILED=1
fi

# The TUI must type-check.
if [[ -d tui/node_modules ]]; then
  if ! (cd tui && npx --no-install tsc --noEmit -p .); then
    print -u2 "check-agent-rules: tui does not type-check"
    FAILED=1
  fi
else
  print -u2 "check-agent-rules: skipped the TUI type check; run 'npm ci' in tui/ first"
fi

exit $FAILED

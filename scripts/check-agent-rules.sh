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

# The TUI help line keeps two spaces between hints.
if ! python3 - tui/src/app-blessed.ts <<'PY'
import re, sys
src = open(sys.argv[1]).read()
m = re.search(r"const navigationLine = '([^']*)'", src)
if not m:
    sys.exit("navigationLine not found")
bad = [i for i in (x.start() for x in re.finditer(r"\{bold\}", m.group(1))) if i and m.group(1)[max(0, i - 2):i] != "  "]
sys.exit(1 if bad else 0)
PY
then
  print -u2 "check-agent-rules: separate each hint in tui navigationLine with two spaces"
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

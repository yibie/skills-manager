# shellcheck shell=bash
# Shared helpers for pi.sh, amp.sh and opencode.sh. Source after `set -euo pipefail`.
#
# Every script builds its fixture in a fresh `mktemp -d` and never edits a real harness
# config. The guard below hashes the real files at start and end so that a run that
# touched any of them fails loudly (exit 70).

nsr_lib_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

NSR_REAL_HOME=${NSR_REAL_HOME:-$HOME}
NSR_FAILED=0
NSR_FIXTURE=""
NSR_SUMS_BEFORE=""

nsr_die() { echo "$1" >&2; exit "${2:-1}"; }

nsr_require() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || nsr_die "$tool is required" 69
  done
}

nsr_utc_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

nsr_nonce() { uuidgen | tr 'A-Z' 'a-z' | tr -d '-'; }

# Hash every real file the brief forbids touching. Missing files are listed as ABSENT so
# that a newly created file also counts as a change.
nsr_real_sums() {
  local h=$NSR_REAL_HOME f found=0
  for f in "$h/.pi/agent/settings.json" "$h/.pi/agent/trust.json" "$h/.config/amp/settings.json"; do
    if [[ -e $f ]]; then shasum -a 256 "$f"; else echo "ABSENT $f"; fi
  done
  if [[ -d $h/.config/opencode ]]; then
    while IFS= read -r f; do
      if [[ -f $f ]]; then shasum -a 256 "$f"; else echo "ENTRY $f"; fi
    done < <(find "$h/.config/opencode" | LC_ALL=C sort)
  else
    echo "ABSENT $h/.config/opencode"
  fi
  for f in "$h"/.local/share/opencode/opencode.db*; do
    [[ -e $f ]] || continue
    shasum -a 256 "$f"
    found=1
  done
  ((found)) || echo "ABSENT $h/.local/share/opencode/opencode.db*"
}

nsr_guard_start() {
  NSR_SUMS_BEFORE=$(nsr_real_sums)
  echo "SAFETY baseline:"
  echo "$NSR_SUMS_BEFORE" | sed 's/^/  /'
}

# Returns 70 if any guarded file changed.
nsr_guard_check() {
  local after
  after=$(nsr_real_sums)
  if [[ $after == "$NSR_SUMS_BEFORE" ]]; then
    echo "SAFETY unchanged: $(echo "$after" | wc -l | tr -d ' ') guarded entries match the baseline"
    return 0
  fi
  echo "SAFETY CHANGED: real harness state differs from the baseline" >&2
  diff <(echo "$NSR_SUMS_BEFORE") <(echo "$after") >&2 || true
  return 70
}

nsr_make_fixture() {
  NSR_FIXTURE=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/nsr-$1.XXXXXX")" && pwd -P)
  mkdir -p "$NSR_FIXTURE/sm/library/skills" "$NSR_FIXTURE/sm/collections"
}

# nsr_make_skill <name> <token>
nsr_make_skill() {
  local dir=$NSR_FIXTURE/sm/library/skills/$1
  mkdir -p "$dir"
  printf -- '---\nname: %s\ndescription: Native route canary %s. Token %s.\n---\n\n%s\n' \
    "$1" "$1" "$2" "$2" > "$dir/SKILL.md"
}

# nsr_make_collection <slug> <member>...
nsr_make_collection() {
  local slug=$1 member
  shift
  local dir=$NSR_FIXTURE/sm/collections/$slug
  mkdir -p "$dir/skills" "$dir/.claude-plugin"
  printf '{"name":"%s","version":"0.0.1","description":"Skills Manager native route canary"}\n' \
    "$slug" > "$dir/.claude-plugin/plugin.json"
  printf '{"name":"%s","version":"0.0.1","pi":{"skills":["./skills"]},"skillsManager":{"managed":true}}\n' \
    "$slug" > "$dir/package.json"
  for member in "$@"; do
    ln -s "../../../library/skills/$member" "$dir/skills/$member"
  done
}

nsr_add_member() { ln -s "../../../library/skills/$2" "$NSR_FIXTURE/sm/collections/$1/skills/$2"; }
nsr_remove_member() { rm "$NSR_FIXTURE/sm/collections/$1/skills/$2"; }

nsr_sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

# nsr_evidence <harness> <version> <scenario> <probe> <started> <result> <reason|-> <method> <lines-file>
# Writes one evidence JSON and records failures in NSR_FAILED.
nsr_evidence() {
  [[ $6 == passed || $6 == notRun ]] || NSR_FAILED=1
  python3 -I "$nsr_lib_dir/route-evidence.py" \
    --out-dir "$NSR_EVIDENCE_DIR" --harness "$1" --version "$2" --scenario "$3" \
    --probe "$4" --started "$5" --result "$6" --reason "$7" --method "$8" \
    --fixture "$NSR_FIXTURE" --home "$NSR_REAL_HOME" --lines "$9"
  if [[ $7 == - ]]; then echo "SCENARIO $3: $6"; else echo "SCENARIO $3: $6 ($7)"; fi
}

# Override in a script to stop servers before the guard runs.
nsr_cleanup_hook() { :; }

# Install with `trap nsr_finish EXIT`. Stops servers, re-checks the guard, removes the
# fixture (set NSR_KEEP_FIXTURE=1 to keep it), and turns a failed scenario into exit 1.
nsr_finish() {
  local rc=$? guard=0
  trap - EXIT
  nsr_cleanup_hook || true
  nsr_guard_check || guard=$?
  if [[ -n $NSR_FIXTURE && -z ${NSR_KEEP_FIXTURE:-} ]]; then
    rm -rf "$NSR_FIXTURE"
  elif [[ -n $NSR_FIXTURE ]]; then
    echo "fixture kept: $NSR_FIXTURE"
  fi
  ((guard == 0)) || exit "$guard"
  ((rc != 0)) && exit "$rc"
  ((NSR_FAILED == 0)) || exit 1
  exit 0
}

# Drop inherited variables that could add config sources outside the fixture.
nsr_unset_prefix() {
  local name
  while IFS= read -r name; do
    unset "$name"
  done < <(compgen -e | grep -E "^$1" || true)
}

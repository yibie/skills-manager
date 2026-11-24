#!/usr/bin/env bash
# OpenCode native-route canary (spec §4.2 OpenCode row, §7.1 row 5). Zero LLM calls.
# Observes skills with `opencode serve` plus `GET /api/skill`.
#
# HARD RULE: every opencode process runs with HOME and all four XDG_* variables inside the
# fixture. A Phase 0 call without them migrated the user's real database. All calls go
# through run_opencode, which refuses to start otherwise. The API is read with curl.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/route-common.sh
source "$here/lib/route-common.sh"

nsr_require python3 shasum uuidgen curl
opencode_bin=$(command -v opencode || true)
[[ -n $opencode_bin ]] || nsr_die "opencode executable not found" 69
[[ $# -le 1 ]] || nsr_die "usage: $0 [--version | <evidence-dir>]" 64

nsr_unset_prefix OPENCODE_
unset XDG_RUNTIME_DIR XDG_CONFIG_DIRS XDG_DATA_DIRS

isolate() { # isolate <fixture-root>: point HOME and all XDG dirs into the fixture
  export HOME=$1/home
  export XDG_CONFIG_HOME=$1/xdg/config XDG_DATA_HOME=$1/xdg/data
  export XDG_STATE_HOME=$1/xdg/state XDG_CACHE_HOME=$1/xdg/cache
  mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME"
}

check_isolated() { # check_isolated <fixture-root>
  local v
  [[ -n $1 && -d $1 ]] || nsr_die "refusing to run opencode: no fixture" 70
  for v in HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME OPENCODE_SERVER_PASSWORD; do
    [[ -n ${!v:-} ]] || nsr_die "refusing to run opencode: $v is not set" 70
  done
  for v in HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME; do
    [[ ${!v} == "$1"/* ]] || nsr_die "refusing to run opencode: $v=${!v} is outside the fixture" 70
  done
}

# The only way this script starts opencode. Call it in a subshell:
# (run_opencode <fixture-root> <cwd> <args>...)
run_opencode() {
  check_isolated "$1"
  cd "$2"
  exec "$opencode_bin" "${@:3}"
}

if [[ ${1:-} == --version ]]; then
  version_root=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/nsr-opencode-version.XXXXXX")" && pwd -P)
  isolate "$version_root"
  OPENCODE_SERVER_PASSWORD=$(nsr_nonce)
  export OPENCODE_SERVER_PASSWORD
  check_isolated "$version_root"
  rc=0
  (run_opencode "$version_root" "$version_root" --version) || rc=$?
  rm -rf "$version_root"
  exit "$rc"
fi
NSR_EVIDENCE_DIR=${1:-$here/evidence}

nsr_guard_start
trap nsr_finish EXIT

nsr_make_fixture opencode
F=$NSR_FIXTURE
isolate "$F"
password=$(nsr_nonce)
OPENCODE_SERVER_PASSWORD=$password
export OPENCODE_SERVER_PASSWORD
check_isolated "$F"
oc_version=$( (run_opencode "$F" "$F" --version) | head -n 1 | sed 's/^opencode //')
method="opencode serve with fixture HOME and XDG_CONFIG_HOME/XDG_DATA_HOME/XDG_STATE_HOME/XDG_CACHE_HOME, curl GET /api/skill after the first non-empty listing"

nonce=$(nsr_nonce)
tag=nsr${nonce:0:10}
a=$tag-a b=$tag-b c=$tag-c p=$tag-p n=$tag-n m=$tag-m
for v in a b c p; do
  nsr_make_skill "${!v}" "NSR_${nonce}_LIB_$(echo "$v" | tr 'a-z' 'A-Z')"
done
slug=sm-$tag
pslug=sm-$tag-proj
nsr_make_collection "$slug" "$a" "$b"
nsr_make_collection "$pslug" "$p"
col=$F/sm/collections/$slug
pcol=$F/sm/collections/$pslug
gdir=$XDG_CONFIG_HOME/opencode
mkdir -p "$gdir" "$F/out" "$F/proj-empty" "$F/proj-b"
probe_id=opencode-$tag

server_pid=""
port=""
nsr_cleanup_hook() { stop_server; }

start_server() { # start_server <cwd>
  stop_server
  check_isolated "$F"
  port=$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  (run_opencode "$F" "$1" serve --hostname 127.0.0.1 --port "$port") >> "$F/out/serve.log" 2>&1 &
  server_pid=$!
  server_dir=$1
}

stop_server() {
  [[ -n $server_pid ]] || return 0
  kill "$server_pid" 2>/dev/null || true
  wait "$server_pid" 2>/dev/null || true
  server_pid=""
}

fetch() { # fetch <file>: one GET /api/skill for the server's directory
  curl -sS -g -u "opencode:$password" --max-time 10 --get \
    --data-urlencode "location[directory]=$server_dir" \
    "http://127.0.0.1:$port/api/skill" > "$1" 2>/dev/null || true
}

# Poll past the empty listing the server returns while it is still loading.
wait_ready() {
  local raw=$F/out/ready.json
  for _ in $(seq 1 60); do
    fetch "$raw"
    grep -q '"id":"opencode"' "$raw" && { sleep 1.5; return 0; }
    sleep 0.5
  done
  echo "OPENCODE_NOT_READY after 30s"
  return 1
}

list() { # list <label>: print filtered listing of the running server
  local raw=$F/out/raw-$1.json
  fetch "$raw"
  echo "PROBE $1 cwd=$server_dir"
  python3 -I "$here/lib/opencode-filter.py" "$raw" "$tag" || true
}

serve_and_list() { # serve_and_list <cwd> <label>
  start_server "$1"
  wait_ready || true
  list "$2"
  stop_server
}

global_config() { # global_config <json|-> ; writes opencode.json, or removes it with -
  rm -f "$gdir/opencode.json" "$gdir/opencode.jsonc"
  [[ $1 == - ]] || printf '%s\n' "$1" > "$gdir/opencode.json"
}
has() { grep -q -- "$2" "$1"; }
skill_line() { echo "SKILL $1 name=$1 path=$2/$1/SKILL.md"; }

# 5a: absolute path to collections/<slug>/skills in the global skills array. Member $d has a
# frontmatter name that differs from its directory name, to show which one becomes the ID.
started=$(nsr_utc_now); out=$F/out/5a.txt
d=$tag-d
mkdir -p "$F/sm/library/skills/$d"
printf -- '---\nname: %s-front\ndescription: Native route canary %s.\n---\n\nNSR_%s_LIB_D\n' "$d" "$d" "$nonce" \
  > "$F/sm/library/skills/$d/SKILL.md"
nsr_add_member "$slug" "$d"
global_config "{\"skills\":[\"$col/skills\"]}"
{
  echo "GLOBAL $(cat "$gdir/opencode.json")"
  echo "MEMBER $d frontmatter name=$d-front"
  serve_and_list "$F/proj-empty" global-absolute
} > "$out"
result=failed reason="expected $a and $b from $col/skills, and ID $d (directory name) not $d-front"
if has "$out" "$(skill_line "$a" "$col/skills")" && has "$out" "$(skill_line "$b" "$col/skills")" &&
  has "$out" "^SKILL $d name=" && ! has "$out" "^SKILL $d-front "; then
  result=passed reason=-
fi
nsr_remove_member "$slug" "$d"
nsr_evidence opencode "$oc_version" 5a-global-absolute-path "$probe_id" "$started" "$result" "$reason" "$method" "$out"

# 5b: project opencode.json only; another directory does not see it.
started=$(nsr_utc_now); out=$F/out/5b.txt
global_config -
printf '%s\n' "{\"skills\":[\"$pcol/skills\"]}" > "$F/proj-b/opencode.json"
{
  echo "PROJECT $(cat "$F/proj-b/opencode.json")"
  serve_and_list "$F/proj-b" project
} > "$out.1"
serve_and_list "$F/proj-empty" other-directory > "$out.2"
cat "$out.1" "$out.2" > "$out"
result=failed reason="expected $p only in the project directory"
if has "$out.1" "$(skill_line "$p" "$pcol/skills")" && ! has "$out.1" "SKILL $a " &&
  ! has "$out.2" "SKILL $p "; then
  result=passed reason=-
fi
nsr_evidence opencode "$oc_version" 5b-project-opencode-json "$probe_id" "$started" "$result" "$reason" "$method" "$out"

# 5c: global and project entries combine.
started=$(nsr_utc_now); out=$F/out/5c.txt
global_config "{\"skills\":[\"$col/skills\"]}"
{
  echo "GLOBAL $(cat "$gdir/opencode.json")"; echo "PROJECT $(cat "$F/proj-b/opencode.json")"
  serve_and_list "$F/proj-b" global-plus-project
} > "$out"
result=failed reason="expected $a, $b and $p together"
if has "$out" "SKILL $a " && has "$out" "SKILL $b " && has "$out" "SKILL $p "; then
  result=passed reason=-
fi
nsr_evidence opencode "$oc_version" 5c-global-and-project-combine "$probe_id" "$started" "$result" "$reason" "$method" "$out"

# 5d: content and member changes reach a running server without a restart.
started=$(nsr_utc_now); out=$F/out/5d.txt
global_config "{\"skills\":[\"$col/skills\"]}"
start_server "$F/proj-empty"
pid_before=$server_pid
{
  wait_ready || true
  list before-change
} > "$out.1"
new_token=NSR_${nonce}_LIB_A_EDITED
nsr_make_skill "$a" "$new_token"
nsr_add_member "$slug" "$c"
nsr_remove_member "$slug" "$b"
t0=$(python3 -I -c 'import time; print(time.time())')
seen=no
for _ in $(seq 1 60); do
  list poll > "$out.poll"
  if has "$out.poll" "SKILL $a .*content=$new_token" && has "$out.poll" "SKILL $c " && ! has "$out.poll" "SKILL $b "; then
    seen=yes
    break
  fi
  sleep 0.5
done
elapsed=$(python3 -I -c "import time; print(f'{time.time() - $t0:.1f}')")
{
  echo "CHANGE rewrote $a SKILL.md with $new_token, added member $c, removed member $b"
  cat "$out.poll"
  echo "RESULT changesVisible=$seen elapsedSeconds=$elapsed samePid=$([[ $server_pid == "$pid_before" ]] && kill -0 "$server_pid" 2>/dev/null && echo yes || echo no)"
} > "$out.2"
stop_server
cat "$out.1" "$out.2" > "$out"
result=failed reason="changes not visible within 30s on the running server"
if has "$out.1" "SKILL $a " && has "$out.1" "SKILL $b " && [[ $seen == yes ]] && has "$out.2" "samePid=yes"; then
  result=passed reason=-
fi
nsr_evidence opencode "$oc_version" 5d-live-content-and-member-change "$probe_id" "$started" "$result" "$reason" "$method" "$out"
nsr_make_skill "$a" "NSR_${nonce}_LIB_A"
nsr_add_member "$slug" "$b"
nsr_remove_member "$slug" "$c"

# 5e: a config entry beats a native directory skill with the same ID (fixture HOME only).
started=$(nsr_utc_now); out=$F/out/5e.txt
native_skill() { # native_skill <dir> <name> <token>
  mkdir -p "$1/$2"
  printf -- '---\nname: %s\ndescription: Native route canary native copy %s.\n---\n\n%s\n' "$2" "$2" "$3" > "$1/$2/SKILL.md"
}
native_skill "$HOME/.claude/skills" "$a" "NSR_${nonce}_NATIVE_A"
native_skill "$HOME/.claude/skills" "$n" "NSR_${nonce}_NATIVE_N"
native_skill "$HOME/.agents/skills" "$b" "NSR_${nonce}_NATIVE_B"
native_skill "$HOME/.agents/skills" "$m" "NSR_${nonce}_NATIVE_M"
global_config "{\"skills\":[\"$col/skills\"]}"
{
  echo "NATIVE ~/.claude/skills: $a $n; ~/.agents/skills: $b $m (fixture HOME)"
  serve_and_list "$F/proj-empty" config-vs-native
} > "$out"
result=failed reason="expected native-only $n and $m listed, and $a/$b listed once each with library content"
if has "$out" "SKILL $n .*NATIVE_N" && has "$out" "SKILL $m .*NATIVE_M" &&
  [[ $(grep -c "^SKILL $a " "$out") == 1 && $(grep -c "^SKILL $b " "$out") == 1 ]] &&
  has "$out" "SKILL $a .*content=NSR_${nonce}_LIB_A" && has "$out" "SKILL $b .*content=NSR_${nonce}_LIB_B"; then
  result=passed reason=-
fi
nsr_evidence opencode "$oc_version" 5e-config-beats-native-same-id "$probe_id" "$started" "$result" "$reason" "$method" "$out"
rm -rf "$HOME/.claude" "$HOME/.agents"

# 5f: JSONC with comments and a trailing comma is accepted.
started=$(nsr_utc_now); out=$F/out/5f-jsonc.txt
global_config -
cat > "$gdir/opencode.jsonc" <<JSONC
// Skills Manager native route canary
{
  /* block comment */
  "skills": [
    "$col/skills", // trailing comma follows
  ],
}
JSONC
{
  sed 's/^/JSONC /' "$gdir/opencode.jsonc"
  serve_and_list "$F/proj-empty" jsonc
} > "$out"
result=failed reason="expected $a and $b from opencode.jsonc"
has "$out" "SKILL $a " && has "$out" "SKILL $b " && result=passed reason=-
nsr_evidence opencode "$oc_version" 5f-jsonc-comments-trailing-comma "$probe_id" "$started" "$result" "$reason" "$method" "$out"

# 5f: a malformed global file is dropped; the server still answers and the project file loads.
started=$(nsr_utc_now); out=$F/out/5f-malformed.txt
global_config -
printf '%s\n' "{\"skills\": [\"$col/skills\"" > "$gdir/opencode.json"
log_mark=$(find "$XDG_DATA_HOME" -type f -name '*.log' 2>/dev/null | wc -l | tr -d ' ')
{
  echo "GLOBAL_MALFORMED $(cat "$gdir/opencode.json")"
  echo "PROJECT $(cat "$F/proj-b/opencode.json")"
  serve_and_list "$F/proj-b" malformed-global
  echo "LOG_FILES under XDG_DATA_HOME before serve: $log_mark"
  log_lines=$F/out/log-lines.txt
  { find "$XDG_DATA_HOME" -type f -name '*.log' -print0 | xargs -0 cat 2>/dev/null || true; } |
    { grep -i -E 'error|warn|invalid|pars' || true; } | { grep -F "$gdir/opencode.json" || true; } | tail -n 5 > "$log_lines"
  if [[ -s $log_lines ]]; then sed 's/^/LOG /' "$log_lines"; else echo "LOG none mentioning $gdir/opencode.json"; fi
} > "$out"
result=failed reason="expected the server to answer, $p to load and $a/$b to be absent"
if has "$out" "builtinOpencodeSkill=yes" && has "$out" "SKILL $p " && ! has "$out" "SKILL $a " && ! has "$out" "SKILL $b "; then
  result=passed reason=-
fi
nsr_evidence opencode "$oc_version" 5f-malformed-file-dropped "$probe_id" "$started" "$result" "$reason" "$method" "$out"

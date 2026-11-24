#!/usr/bin/env bash
# Native skill route canary for Claude Code (plan Task 0, spec §3, §4.2, §7.1).
#
# Route under test: a local marketplace root with library/skills/<name> (real dirs, not a
# plugin) and collections/<slug>/skills/<name> -> ../../../library/skills/<name>. Enable only
# by writing enabledPlugins."<slug>@<mkt>": true. Never runs `claude plugin install`.
#
# Every run uses a fresh fixture under $TMPDIR and a unique marketplace name
# smcanary-<hex>. It backs up ~/.claude/settings.json and ~/.claude/plugins/*.json, cleans up
# after every scenario and on exit, restores with cp -p and verifies with cmp.
# It only reads ~/.claude.json.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: claude-code.sh --version
       claude-code.sh <scenario...|all> [--evidence-dir <dir>] [--model-calls <n>]
scenarios: 1a 1b 1c 1d 1e 1f 1g 1h 1i 4 G1 G2 G3 G4
--model-calls n  allow up to n real model calls (nonce checks), hard max 6; default 0
EOF
  exit 64
}

claude_bin=$(command -v claude || true)
[[ -n $claude_bin ]] || { echo "claude executable not found" >&2; exit 69; }
if [[ ${1:-} == --version ]]; then
  exec "$claude_bin" --version
fi

timeout_bin=$(command -v gtimeout || command -v timeout || true)
[[ -n $timeout_bin ]] || { echo "timeout or gtimeout is required" >&2; exit 69; }
for tool in python3 shasum script; do
  command -v "$tool" >/dev/null || { echo "$tool is required" >&2; exit 69; }
done
amp_bin=$(command -v amp || true)
tmux_bin=$(command -v tmux || true)

script_dir=$(cd "$(dirname "$0")" && pwd)
evidence_dir=$script_dir/evidence
model_call_budget=0
all_scenarios=(1a 1b 1c 1d 1e 1f 1g 1h 1i 4 G1 G2 G3 G4)
scenarios=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --evidence-dir) [[ $# -ge 2 ]] || usage; evidence_dir=$2; shift 2 ;;
    --model-calls) [[ $# -ge 2 && $2 =~ ^[0-6]$ ]] || usage; model_call_budget=$2; shift 2 ;;
    all) scenarios+=("${all_scenarios[@]}"); shift ;;
    1a|1b|1c|1d|1e|1f|1g|1h|1i|4|G1|G2|G3|G4) scenarios+=("$1"); shift ;;
    *) usage ;;
  esac
done
[[ ${#scenarios[@]} -gt 0 ]] || usage
mkdir -p "$evidence_dir"
evidence_dir=$(cd "$evidence_dir" && pwd -P)

# Variables inherited from a parent Claude Code session must not leak into the reader.
claude_env=(env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE_MESSAGING_SOCKET
  -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION
  -u CLAUDE_CODE_SESSION_ATTENDED -u CLAUDE_PID -u CLAUDE_CODE_CHILD_NOTES_DIR
  -u CLAUDE_EFFORT -u CLAUDE_CODE_EXECPATH -u AI_AGENT)

CLAUDE_DIR=$HOME/.claude
PLUG=$CLAUDE_DIR/plugins
SETTINGS=$CLAUDE_DIR/settings.json
CLAUDE_JSON=$HOME/.claude.json
reader_version=$("$timeout_bin" 30 "${claude_env[@]}" "$claude_bin" --version)
version_short=${reader_version%% *}

run_id=$(python3 -c 'import secrets; print(secrets.token_hex(4))')
MKT=smcanary-$run_id
SK=smtest-$run_id
tmp_base=${TMPDIR:-/tmp}
lock_dir=${tmp_base%/}/smcanary-claude-code.lock
mkdir "$lock_dir" 2>/dev/null || { echo "another canary run holds $lock_dir" >&2; exit 75; }
FX=$(cd "$(mktemp -d "${tmp_base%/}/smcanary.XXXXXX")" && pwd -P)
OUT=$FX/out
BK=$FX/backup
mkdir -p "$OUT" "$BK" "$OUT/nonces"
echo 0 > "$OUT/model-calls"
: > "$OUT/uninstall-log.jsonl"
echo "fixture: $FX  marketplace: $MKT  reader: $reader_version" >&2

# ---------- backups ----------
backup_files=("$SETTINGS")
for f in "$PLUG"/*.json; do [[ -f $f ]] && backup_files+=("$f"); done
backup_name() { local p=$1; p=${p#"$HOME/"}; echo "${p//\//__}"; }
for f in "${backup_files[@]}"; do cp -p "$f" "$BK/$(backup_name "$f")"; done
mandated_restore() {
  case $1 in "$SETTINGS"|"$PLUG/known_marketplaces.json"|"$PLUG/installed_plugins.json") return 0 ;; esac
  return 1
}
python3 - "$CLAUDE_JSON" "$MKT" > "$OUT/claude-json-start.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(json.dumps({"declinedPlugins": d.get("declinedPlugins"),
                  "testKeyHits": sys.argv[2] in json.dumps(d)}))
PY

# ---------- helpers ----------
cc() { "$timeout_bin" "$1" "${claude_env[@]}" "$claude_bin" "${@:2}"; }

json_edit() { # json_edit <file> <set|del> <key>  (enabledPlugins.<key>; atomic, 2-space indent)
  python3 - "$@" <<'PY'
import json, os, sys, tempfile
path, op, key = sys.argv[1:4]
data = json.load(open(path)) if os.path.exists(path) else {}
ep = data.setdefault("enabledPlugins", {})
if op == "set":
    ep[key] = True
else:
    ep.pop(key, None)
    if not ep:
        data.pop("enabledPlugins", None)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
with os.fdopen(fd, "w") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write("\n")
if os.path.exists(path):
    os.chmod(tmp, os.stat(path).st_mode & 0o777)
os.replace(tmp, path)
PY
}
enable_user() { json_edit "$SETTINGS" set "$1@$MKT"; }
disable_user() { json_edit "$SETTINGS" del "$1@$MKT"; }
enable_proj() { mkdir -p "$FX/proj/.claude"; json_edit "$FX/proj/.claude/$2" set "$1@$MKT"; }

key() { printf '%s\n' "$*" >> "$OUT/$scenario.key"; }

mk_skill() { # mk_skill <dir> <name> <label>
  local nonce
  nonce=SMNONCE_${run_id}_${scenario}_$3_$(python3 -c 'import secrets; print(secrets.token_hex(6))')
  mkdir -p "$1"
  cat > "$1/SKILL.md" <<EOF
---
name: $2
description: Skills Manager canary skill $2. Use only when explicitly invoked.
---
When invoked, reply with only this exact nonce and nothing else: $nonce
EOF
  printf '%s' "$nonce" > "$OUT/nonces/$scenario-$3"
}

link_member() { ln -s "../../../library/skills/$2" "$FX/sm/collections/$1/skills/$2"; }
mk_collection() {
  local slug=$1 d=$FX/sm/collections/$1
  mkdir -p "$d/.claude-plugin" "$d/skills"
  printf '{"name":"%s","version":"0.0.1","description":"%s canary","metadata":{"managed-by":"skills-manager"}}\n' "$slug" "$slug" > "$d/.claude-plugin/plugin.json"
  printf '{"name":"%s","skillsManager":{"managed":true},"pi":{"skills":["./skills"]}}\n' "$slug" > "$d/package.json"
}
write_marketplace() {
  python3 - "$FX/sm/.claude-plugin/marketplace.json" "$MKT" "$@" <<'PY'
import json, sys
path, name, slugs = sys.argv[1], sys.argv[2], sys.argv[3:]
json.dump({"name": name, "owner": {"name": "skills-manager canary"},
           "metadata": {"managed-by": "skills-manager"},
           "plugins": [{"name": s, "source": f"./collections/{s}", "description": s} for s in slugs]},
          open(path, "w"), indent=2)
PY
}

build_fixture() {
  rm -rf "$FX/sm" "$FX/proj" "$FX/external"
  mkdir -p "$FX/sm/.claude-plugin" "$FX/sm/library/skills" "$FX/sm/store" "$FX/proj" "$FX/external"
  mk_skill "$FX/sm/library/skills/$SK-a" "$SK-a" a
  mk_skill "$FX/sm/library/skills/$SK-b" "$SK-b" b
  # c: chained link whose end stays inside the marketplace root
  mk_skill "$FX/sm/store/$SK-c" "$SK-c" c
  ln -s "../../store/$SK-c" "$FX/sm/library/skills/$SK-c"
  # d: chained link whose end is outside the marketplace root
  mk_skill "$FX/external/$SK-d" "$SK-d" d
  ln -s "$FX/external/$SK-d" "$FX/sm/library/skills/$SK-d"
  mk_collection sm-c1
  for s in a b c d; do link_member sm-c1 "$SK-$s"; done
  mk_collection sm-c2
  link_member sm-c2 "$SK-a"
  write_marketplace sm-c1 sm-c2
  echo '{}' > "$FX/amp-empty-settings.json"
}

layout_summary() {
  (cd "$FX" && find sm proj -mindepth 1 \( -name .git -prune \) -o -print | LC_ALL=C sort | while read -r p; do
    if [[ -L $p ]]; then echo "$p -> $(readlink "$p")"; elif [[ -d $p ]]; then echo "$p/"; else echo "$p"; fi
  done)
}

register() {
  cc 90 plugin marketplace add "$FX/sm" > "$OUT/$scenario-mkt-add.txt" 2>&1
  key "marketplace add: $(tr '\n' ' ' < "$OUT/$scenario-mkt-add.txt")"
}

observe() { # observe <tag> <cwd> ; zero-LLM init probe
  local tag=$1 cwd=$2 raw=$OUT/init-$scenario-$1.jsonl
  (cd "$cwd" && cc 120 -p "hi" --model smtest-nonexistent-model --no-session-persistence \
      --tools "" --output-format stream-json --verbose > "$raw" 2> "$raw.stderr") || true
  python3 - "$raw" "$SK" "$MKT" "$PLUG" "$OUT/obs-$scenario-$tag.json" <<'PY'
import json, os, sys
raw, sk, mkt, plug, out = sys.argv[1:6]
init = None
for line in open(raw):
    try:
        d = json.loads(line)
    except ValueError:
        continue
    if d.get("subtype") == "init":
        init = d
        break
obs = {"initFound": init is not None}
if init:
    obs["skills"] = sorted(s for s in init.get("skills", []) if sk in str(s))
    obs["slashCommands"] = sorted(s for s in init.get("slash_commands", []) if sk in str(s))
    obs["plugins"] = [p for p in init.get("plugins", []) if mkt in str(p)]
    obs["totalSkills"] = len(init.get("skills", []))
obs["cacheDirExists"] = os.path.exists(os.path.join(plug, "cache", mkt))
ip = json.load(open(os.path.join(plug, "installed_plugins.json")))
obs["installRecords"] = {k: v for k, v in ip.get("plugins", {}).items() if k.endswith("@" + mkt)}
for recs in obs["installRecords"].values():
    for r in recs:
        r["installPathExists"] = os.path.exists(r.get("installPath", ""))
json.dump(obs, open(out, "w"), indent=2)
PY
  key "init[$tag] skills=$(jq_c "$OUT/obs-$scenario-$tag.json" skills) plugins=$(jq_c "$OUT/obs-$scenario-$tag.json" plugins) cacheDirExists=$(jq_c "$OUT/obs-$scenario-$tag.json" cacheDirExists)"
  key "installRecords[$tag]=$(jq_c "$OUT/obs-$scenario-$tag.json" installRecords)"
}
jq_c() { python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get(sys.argv[2]), separators=(",",":")))' "$1" "$2"; }
has_skill() { python3 -c 'import json,sys; sys.exit(0 if sys.argv[2] in json.load(open(sys.argv[1])).get("skills", []) else 1)' "$OUT/obs-$scenario-$1.json" "$2"; }
plugin_path() { python3 -c 'import json,sys; print(" ".join(p.get("path","") for p in json.load(open(sys.argv[1])).get("plugins", []) if p.get("name")==sys.argv[2]))' "$OUT/obs-$scenario-$1.json" "$2"; }
cache_absent() { [[ ! -e $PLUG/cache/$MKT ]]; }

details() { # details <slug> <cwd>
  (cd "$2" && cc 60 plugin details "$1@$MKT" > "$OUT/details-$scenario-$1.txt" 2>&1) || true
  key "plugin details $1@$MKT: $(tr '\n' '|' < "$OUT/details-$scenario-$1.txt" | cut -c1-600)"
}

declined() { # declined <tag>
  python3 - "$CLAUDE_JSON" "$MKT" "$1" <<'PY' >> "$OUT/$scenario.key"
import json, sys
d = json.load(open(sys.argv[1]))
dp = d.get("declinedPlugins")
mine = [x for x in (dp or []) if sys.argv[2] in str(x)] if isinstance(dp, list) else dp
print(f"~/.claude.json declinedPlugins[{sys.argv[3]}] testEntries={json.dumps(mine)} all={json.dumps(dp)}")
PY
}

snapshot() { # snapshot <file>
  {
    find "$PLUG" -type f -print0 | xargs -0 shasum -a 256
    shasum -a 256 "$SETTINGS"
    find "$FX/sm" "$FX/proj" \( -type f -o -type l \) -print0 2>/dev/null | while IFS= read -r -d '' p; do
      if [[ -L $p ]]; then echo "link:$(readlink "$p")  $p"; else shasum -a 256 "$p"; fi
    done
  } | LC_ALL=C sort -k2 > "$1"
}
diff_snapshots() { # diff_snapshots <before> <after> -> json
  python3 - "$1" "$2" <<'PY'
import json, sys
def load(p):
    m = {}
    for line in open(p):
        h, _, path = line.rstrip("\n").partition("  ")
        m[path] = h
    return m
a, b = load(sys.argv[1]), load(sys.argv[2])
print(json.dumps({"changed": sorted(k for k in a if k in b and a[k] != b[k]),
                  "removed": sorted(k for k in a if k not in b),
                  "added": sorted(k for k in b if k not in a)}))
PY
}

uninstall() { # uninstall <slug> <scope> [cwd]
  local id=$1@$MKT scope=$2 cwd=${3:-$FX} n
  n=$(wc -l < "$OUT/uninstall-log.jsonl" | tr -d ' ')
  snapshot "$OUT/snap-u$n-before"
  cp -p "$SETTINGS" "$OUT/settings-u$n-before.json"
  local rc=0
  (cd "$cwd" && cc 60 plugin uninstall "$id" --scope "$scope" > "$OUT/uninstall-$n.txt" 2>&1) || rc=$?
  snapshot "$OUT/snap-u$n-after"
  if ! cmp -s "$SETTINGS" "$OUT/settings-u$n-before.json"; then
    key "settings.json changed by uninstall $id: $(diff "$OUT/settings-u$n-before.json" "$SETTINGS" | grep '^[<>]' | tr '\n' ' ')"
  fi
  python3 - "$id" "$scope" "$cwd" "$rc" "$OUT/uninstall-$n.txt" "$(diff_snapshots "$OUT/snap-u$n-before" "$OUT/snap-u$n-after")" "${scenario:-cleanup}" <<'PY' >> "$OUT/uninstall-log.jsonl"
import json, sys
id_, scope, cwd, rc, outp, diff, scen = sys.argv[1:8]
print(json.dumps({"scenario": scen, "plugin": id_, "scope": scope, "cwd": cwd, "exitCode": int(rc),
                  "output": open(outp).read().strip(), "diff": json.loads(diff)}))
PY
  key "uninstall $id --scope $scope (cwd $cwd) rc=$rc: $(tr '\n' ' ' < "$OUT/uninstall-$n.txt") diff=$(tail -1 "$OUT/uninstall-log.jsonl" | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["diff"]))')"
}

amp_list() { # amp_list <tag>; prints "count=<n> smtest=<json>"
  local raw=$OUT/amp-$scenario-$1.txt
  (cd "$FX/proj" && "$timeout_bin" 90 script -q /dev/null "$amp_bin" skill list --json --settings-file "$FX/amp-empty-settings.json" > "$raw" 2>&1 < /dev/null) || true
  python3 - "$raw" "$SK" "$MKT" <<'PY'
import json, sys
text = open(sys.argv[1], errors="replace").read().replace("\x04", "").replace("\x08", "").replace("\r", "")
start = text.find("{")
try:
    d = json.loads(text[start:text.rfind("}") + 1])
    skills = d.get("skills", [])
except Exception as e:
    print(f"count=-1 smtest=[] parseError={e!r}")
    sys.exit(0)
hits = [s for s in skills if sys.argv[2] in json.dumps(s) or sys.argv[3] in json.dumps(s)]
print(f"count={len(skills)} smtest={json.dumps(hits)}")
PY
}

nonce_check() { # nonce_check <cwd> <invocation> <label>; real model call if budget allows
  local used expected out=$OUT/nonce-$scenario-$3.txt
  used=$(cat "$OUT/model-calls")
  if (( used >= model_call_budget )); then
    key "nonce check /$2: notRun (model call budget $model_call_budget used)"
    return 2
  fi
  echo $((used + 1)) > "$OUT/model-calls"
  expected=$(cat "$OUT/nonces/$scenario-$3")
  (cd "$1" && cc 180 -p --no-session-persistence --permission-mode dontAsk --tools "" \
      --output-format text "/$2 Reply with only the exact nonce from this skill." > "$out" 2>&1) || true
  key "nonce check /$2 expected=$expected got=$(tr '\n' ' ' < "$out" | cut -c1-200)"
  grep -qF "$expected" "$out"
}

emit() { # emit <result> <failureReason|-> [observedJson]
  local result=$1 reason=$2 observed=${3:-null}
  local file
  file=$evidence_dir/claude-code-$version_short-$scenario-$(date -u +%Y-%m-%d).json
  layout_summary > "$OUT/$scenario.layout"
  touch "$OUT/$scenario.key"
  python3 - "$file" "$reader_version" "$scenario" "$MKT" "$result" "$reason" "$OUT/$scenario.key" "$OUT/$scenario.layout" "$observed" "$FX" "$(cat "$OUT/model-calls")" <<'PY'
import datetime, json, os, sys
(file, version, scenario, mkt, result, reason, keyf, layoutf, observed, fx, calls) = sys.argv[1:12]
home = os.path.expanduser("~")
def scrub(text):
    return text.replace(fx, "<fixture>").replace(home, "~")
json.dump({
    "schemaVersion": 1,
    "harness": "claude-code",
    "readerVersion": version,
    "probeID": mkt,
    "scenario": scenario,
    "testedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "result": result,
    "failureReason": None if reason == "-" else reason,
    "observed": json.loads(scrub(observed)),
    "keyOutput": [scrub(l.rstrip("\n")) for l in open(keyf)],
    "fixtureLayout": [scrub(l.rstrip("\n")) for l in open(layoutf)],
    "fixtureRoot": "<fixture> = mktemp -d under $TMPDIR",
    "modelCallsUsedSoFar": int(calls),
}, open(file, "w"), indent=2, ensure_ascii=False)
open(file, "a").write("\n")
PY
  echo "$scenario: $result${reason:+ ($reason)}" >&2
  touch "$OUT/$scenario.emitted"
}

# ---------- cleanup ----------
cleanup_state() {
  set +e
  local f bn
  # 1. enabledPlugins keys for this marketplace
  if grep -qF "@$MKT" "$SETTINGS"; then
    python3 - "$SETTINGS" "$MKT" <<'PY'
import json, os, sys, tempfile
p, mkt = sys.argv[1:3]
d = json.load(open(p))
ep = d.get("enabledPlugins", {})
for k in [k for k in ep if k.endswith("@" + mkt)]:
    del ep[k]
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(p))
with os.fdopen(fd, "w") as f:
    json.dump(d, f, indent=2, ensure_ascii=False); f.write("\n")
os.chmod(tmp, os.stat(p).st_mode & 0o777)
os.replace(tmp, p)
PY
  fi
  # 2. install records Claude Code wrote on its own
  python3 - "$PLUG/installed_plugins.json" "$MKT" <<'PY' | while IFS=$'\t' read -r id scope proj; do
import json, sys
d = json.load(open(sys.argv[1]))
for k, recs in d.get("plugins", {}).items():
    if k.endswith("@" + sys.argv[2]):
        for r in recs:
            print(f"{k}\t{r.get('scope','user')}\t{r.get('projectPath','')}")
PY
    [[ -n $proj && -d $proj ]] || proj=$FX
    uninstall "${id%@*}" "$scope" "$proj"
  done
  # 3. marketplace
  if grep -qF "$MKT" "$PLUG/known_marketplaces.json" 2>/dev/null || grep -qF "$MKT" "$SETTINGS"; then
    cc 60 plugin marketplace remove "$MKT" >> "$OUT/mkt-remove.txt" 2>&1
  fi
  # 4. anything left on disk for this marketplace
  rm -rf "$PLUG/cache/$MKT" "$PLUG/marketplaces/$MKT"
  for f in "$PLUG"/data/*"$MKT"*; do [[ -e $f ]] && rm -rf "$f"; done
  # 5. our own native skill dirs only
  for f in "$CLAUDE_DIR"/skills/"$SK"-*; do [[ -e $f ]] && rm -rf "$f"; done
  # 6. restore and verify backups
  for f in "${backup_files[@]}"; do
    bn=$(backup_name "$f")
    if ! cmp -s "$BK/$bn" "$f"; then
      if grep -qF "$MKT" "$f" || mandated_restore "$f"; then
        diff "$BK/$bn" "$f" > "$OUT/drift-$bn.$(date +%s).diff" 2>&1
        cp -p "$BK/$bn" "$f"
      fi
    fi
  done
  set -e
}

verify_clean() { # prints verification lines; returns nonzero if dirty
  set +e
  local f bn bad=0 hits
  for f in "${backup_files[@]}"; do
    bn=$(backup_name "$f")
    if cmp "$BK/$bn" "$f" >/dev/null 2>&1; then echo "cmp ok: $f"
    elif mandated_restore "$f"; then echo "cmp FAILED: $f"; bad=1
    else echo "cmp differs (live cache churn, no test key): $f"; fi
  done
  hits=$(grep -rlF "$MKT" "$SETTINGS" "$PLUG" 2>/dev/null | wc -l | tr -d ' ')
  echo "grep -rlF $MKT ~/.claude/settings.json ~/.claude/plugins: $hits hits"
  [[ $hits == 0 ]] || bad=1
  ls -d "$CLAUDE_DIR"/skills/"$SK"-* >/dev/null 2>&1 && { echo "leftover native skill dir"; bad=1; }
  [[ -e $PLUG/cache/$MKT ]] && { echo "leftover cache dir"; bad=1; }
  echo "~/.claude.json mentions $MKT: $(grep -cF "$MKT" "$CLAUDE_JSON") (read only; not edited)"
  set -e
  return $bad
}

final_cleanup() {
  local rc=$?
  set +e
  [[ -n $tmux_bin ]] && "$tmux_bin" -L "$MKT" kill-server >/dev/null 2>&1
  scenario=cleanup cleanup_state
  verify_clean | tee "$OUT/final-verify.txt" >&2
  local vrc=${PIPESTATUS[0]}
  if [[ $vrc != 0 ]]; then
    echo "CLEANUP NOT VERIFIED; backups kept in $BK" >&2
    rc=70
  fi
  python3 - "$CLAUDE_JSON" "$MKT" > "$OUT/claude-json-end.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(json.dumps({"declinedPlugins": d.get("declinedPlugins"),
                  "testKeyPaths": [k for k, v in d.items() if sys.argv[2] in json.dumps(v) or sys.argv[2] in k]}))
PY
  echo "~/.claude.json at end: $(cat "$OUT/claude-json-end.json")" >&2
  echo "fixture and logs kept in $FX" >&2
  rmdir "$lock_dir" 2>/dev/null
  exit $rc
}
trap final_cleanup EXIT
trap 'exit 130' INT TERM

# ---------- scenarios ----------
s_1a() { # new collection added to an already-registered marketplace
  register
  mk_collection sm-c3
  link_member sm-c3 "$SK-b"
  write_marketplace sm-c1 sm-c2 sm-c3   # no `marketplace update`
  key "added sm-c3 to marketplace.json after marketplace add; no marketplace update"
  enable_proj sm-c3 settings.local.json
  observe after-add "$FX/proj"
  details sm-c3 "$FX/proj"
  if has_skill after-add "sm-c3:$SK-b" && [[ $(plugin_path after-add sm-c3) == "$FX/sm/collections/sm-c3" ]] && cache_absent; then
    emit passed -
  else emit failed "sm-c3 not loaded in place from the edited marketplace.json"; fi
}

s_1b() { # member add/remove without reinstall
  register
  enable_proj sm-c1 settings.local.json
  observe before "$FX/proj"
  rm "$FX/sm/collections/sm-c1/skills/$SK-b"
  mk_skill "$FX/sm/library/skills/$SK-e" "$SK-e" e
  link_member sm-c1 "$SK-e"
  key "removed member $SK-b link, added member $SK-e link; manifest unchanged, no reinstall"
  observe after "$FX/proj"
  local nc=0; nonce_check "$FX/proj" "sm-c1:$SK-e" e || nc=$?
  if has_skill before "sm-c1:$SK-b" && ! has_skill after "sm-c1:$SK-b" && has_skill after "sm-c1:$SK-e" && [[ $nc != 1 ]]; then
    emit passed -
  else emit failed "member change not reflected in a new session"; fi
}

s_1c() { # same skill in two enabled collections; record behavior
  register
  enable_proj sm-c1 settings.local.json
  enable_proj sm-c2 settings.local.json
  observe both "$FX/proj"
  local obs
  obs=$(python3 - "$OUT/obs-1c-both.json" "$SK-a" <<'PY'
import json, sys
o = json.load(open(sys.argv[1])); a = sys.argv[2]
copies = [s for s in o.get("skills", []) if s.endswith(":" + a) or s == a]
print(json.dumps({"copiesOfSameSkill": copies, "count": len(copies),
                  "specClaim": "only one copy appears; prefix depends on enabled set",
                  "matchesSpecClaim": len(copies) == 1}))
PY
)
  key "observed: $obs"
  if python3 -c 'import json,sys; sys.exit(0 if json.loads(sys.argv[1])["count"] >= 1 else 1)' "$obs"; then
    emit passed - "$obs"
  else emit failed "skill from neither collection listed" "$obs"; fi
}

s_1d() { # native ~/.claude/skills same name coexists
  register
  mk_skill "$CLAUDE_DIR/skills/$SK-a" "$SK-a" native
  key "created native $CLAUDE_DIR/skills/$SK-a (removed in cleanup)"
  enable_proj sm-c1 settings.local.json
  observe both "$FX/proj"
  local nc=0; nonce_check "$FX/proj" "$SK-a" native || nc=$?
  if has_skill both "$SK-a" && has_skill both "sm-c1:$SK-a" && [[ $nc != 1 ]]; then
    emit passed -
  else emit failed "bare native name and prefixed plugin name do not both appear"; fi
}

s_1e() { # library is not a plugin; members still accepted
  register
  enable_proj sm-c1 settings.local.json
  observe load "$FX/proj"
  details sm-c1 "$FX/proj"
  key "marketplace.json plugins: $(python3 -c 'import json,sys; print([p["source"] for p in json.load(open(sys.argv[1]))["plugins"]])' "$FX/sm/.claude-plugin/marketplace.json")"
  if has_skill load "sm-c1:$SK-a" && has_skill load "sm-c1:$SK-b" && [[ $(plugin_path load sm-c1) == "$FX/sm/collections/sm-c1" ]]; then
    emit passed -
  else emit failed "collection members linking into unregistered library not loaded"; fi
}

s_1f() { # settings.local.json enabledPlugins honored
  register
  enable_proj sm-c1 settings.local.json
  observe load "$FX/proj"
  local scopes
  scopes=$(python3 -c 'import json,sys; print(",".join(r["scope"] for v in json.load(open(sys.argv[1]))["installRecords"].values() for r in v))' "$OUT/obs-1f-load.json")
  key "install record scopes written by the session: $scopes"
  if has_skill load "sm-c1:$SK-a" && cache_absent; then
    emit passed -
  else emit failed "settings.local.json enabledPlugins not honored"; fi
}

s_1g() { # project-only enable (shared .claude/settings.json), no install, no cache copy
  register
  enable_proj sm-c1 settings.json
  observe load "$FX/proj"
  observe outside "$FX"
  if has_skill load "sm-c1:$SK-a" && [[ $(plugin_path load sm-c1) == "$FX/sm/collections/sm-c1" ]] && cache_absent && ! has_skill outside "sm-c1:$SK-a"; then
    emit passed -
  else emit failed "project-only enable did not load in place, or cache copy created, or leaked outside project"; fi
}

s_1h() { # chained link ending outside root is dropped; ending inside root kept
  register
  enable_proj sm-c1 settings.local.json
  observe load "$FX/proj"
  details sm-c1 "$FX/proj"
  local nc=0; nonce_check "$FX/proj" "sm-c1:$SK-c" c || nc=$?
  if has_skill load "sm-c1:$SK-c" && ! has_skill load "sm-c1:$SK-d" && has_skill load "sm-c1:$SK-a" && [[ $nc != 1 ]]; then
    emit passed -
  else emit failed "chained-link handling differs from spec 1h"; fi
}

s_1i() { # user-level enabledPlugins only, no cache copy
  register
  enable_user sm-c1
  observe load "$FX/proj"
  local nc=0; nonce_check "$FX/proj" "sm-c1:$SK-a" a || nc=$?
  local user_rec
  user_rec=$(python3 -c 'import json,sys; print(any(r["scope"]=="user" for v in json.load(open(sys.argv[1]))["installRecords"].values() for r in v))' "$OUT/obs-1i-load.json")
  key "user install record written by session: $user_rec"
  if has_skill load "sm-c1:$SK-a" && [[ $(plugin_path load sm-c1) == "$FX/sm/collections/sm-c1" ]] && cache_absent && [[ $nc != 1 ]]; then
    emit passed -
  else emit failed "user-level enable did not load in place, or cache copy created"; fi
}

s_4() { # Amp does not see the collection when no cache copy exists
  [[ -n $amp_bin ]] || { emit notRun "amp executable not found"; return; }
  register
  enable_user sm-c1
  observe load "$FX/proj"
  local amp; amp=$(amp_list after-session)
  key "amp skill list --json (empty settings file): $amp"
  local count=${amp#count=}; count=${count%% *}
  if (( count <= 0 )); then emit notRun "amp listing returned no skills (positive control failed)"; return; fi
  if has_skill load "sm-c1:$SK-a" && cache_absent && [[ $amp == *"smtest=[]"* ]]; then
    emit passed -
  else emit failed "Amp listed a canary skill, or Claude Code made a cache copy"; fi
}

s_G1() { # interactive session, project-level enable of never-installed plugin
  [[ -n $tmux_bin ]] || { emit notRun "tmux not found"; return; }
  register
  enable_proj sm-c1 settings.local.json
  local T=("$tmux_bin" -L "$MKT") i screen=$OUT/g1-screen trust_seen=no ready=no
  "${T[@]}" new-session -d -s g1 -x 200 -y 50 -c "$FX/proj" \
    "${claude_env[*]} $claude_bin"
  for i in $(seq 1 40); do
    sleep 1
    "${T[@]}" capture-pane -p -t g1 > "$screen-$i.txt" 2>/dev/null || break
    if grep -qF 'I trust this folder' "$screen-$i.txt"; then
      if [[ $trust_seen == no ]]; then
        trust_seen=yes; cp "$screen-$i.txt" "$OUT/g1-trust.txt"
        # default option is "No, exit"; move to "Yes, I trust this folder"
        "${T[@]}" send-keys -t g1 Down
        sleep 1
        "${T[@]}" send-keys -t g1 Enter
      fi
      continue
    fi
    if grep -qE 'for shortcuts|^│ >|^> |❯' "$screen-$i.txt"; then
      ready=yes; cp "$screen-$i.txt" "$OUT/g1-ready.txt"; break
    fi
  done
  key "trust dialog shown and accepted: $trust_seen; prompt ready: $ready"
  if [[ $ready == no ]]; then
    "${T[@]}" kill-server >/dev/null 2>&1 || true
    emit notRun "interactive prompt did not become ready within 40s"; return
  fi
  sleep 3
  "${T[@]}" capture-pane -p -t g1 > "$OUT/g1-settled.txt"
  "${T[@]}" send-keys -t g1 -l "/sm-c1:"
  sleep 3
  "${T[@]}" capture-pane -p -t g1 > "$OUT/g1-slash.txt"
  "${T[@]}" send-keys -t g1 Escape
  sleep 1
  "${T[@]}" send-keys -t g1 C-c
  sleep 1
  "${T[@]}" send-keys -t g1 C-c
  sleep 2
  "${T[@]}" kill-server >/dev/null 2>&1 || true
  local install_lines visible
  install_lines=$(cat "$OUT"/g1-screen-*.txt "$OUT/g1-settled.txt" "$OUT/g1-slash.txt" | grep -iE 'install|marketplace' | sort -u | head -5 || true)
  visible=$(grep -F "$SK" "$OUT/g1-slash.txt" | sed 's/  */ /g' | head -6 || true)
  key "screen lines mentioning install/marketplace: ${install_lines:-<none>}"
  key "slash menu after typing /sm-c1: : ${visible:-<none>}"
  [[ -f $OUT/g1-trust.txt ]] && key "trust dialog: $(grep -iE 'trust' "$OUT/g1-trust.txt" | head -2 | sed 's/  */ /g' | tr '\n' ' ')"
  key "~/.claude.json projects entry for fixture project (read only): $(python3 -c 'import json,sys; e=json.load(open(sys.argv[1])).get("projects",{}).get(sys.argv[2]); print(json.dumps({k:e[k] for k in e if "rust" in k or "lugin" in k} if e else None))' "$CLAUDE_JSON" "$FX/proj")"
  observe after "$FX/proj"
  key "cache dir $PLUG/cache/$MKT exists after interactive session: $([[ -e $PLUG/cache/$MKT ]] && echo yes || echo no)"
  if [[ -z $install_lines ]] && cache_absent && grep -qF "sm-c1:$SK-a" "$OUT/g1-slash.txt"; then
    emit passed -
  elif [[ -n $install_lines ]]; then emit failed "interactive screen mentioned install/marketplace"
  elif ! cache_absent; then emit failed "interactive session created a cache copy"
  else emit failed "skill not visible in slash menu"; fi
}

s_G2() { # enable -> disable (+uninstall user) -> enable; sm-c2 is never uninstalled earlier in a run
  register
  declined start
  enable_user sm-c2
  observe enable1 "$FX/proj"
  declined after-enable1-session
  disable_user sm-c2
  declined after-key-removed
  uninstall sm-c2 user "$FX"
  declined after-uninstall
  observe disabled "$FX/proj"
  enable_user sm-c2
  observe enable2 "$FX/proj"
  declined after-enable2-session
  local nc=0; nonce_check "$FX/proj" "sm-c2:$SK-a" a || nc=$?
  if has_skill enable1 "sm-c2:$SK-a" && ! has_skill disabled "sm-c2:$SK-a" && has_skill enable2 "sm-c2:$SK-a" && cache_absent && [[ $nc != 1 ]]; then
    emit passed -
  else emit failed "plugin did not load again after disable and uninstall"; fi
}

s_G3() { # dangling user install record
  [[ -n $amp_bin ]] || key "amp not found; Amp check skipped"
  register
  enable_user sm-c1
  observe s1 "$FX/proj"
  local rec
  rec=$(python3 -c 'import json,sys; o=json.load(open(sys.argv[1])); print(json.dumps([r for v in o["installRecords"].values() for r in v if r["scope"]=="user"]))' "$OUT/obs-G3-s1.json")
  key "user record after session 1: $rec"
  if [[ $rec == "[]" ]]; then
    emit notRun "precondition not met: zero-LLM session wrote no user install record"; return
  fi
  observe s2 "$FX/proj"; observe s3 "$FX"; observe s4 "$FX/proj"
  local urc=0
  cc 120 plugin update "sm-c1@$MKT" > "$OUT/G3-update.txt" 2>&1 || urc=$?
  key "claude plugin update sm-c1@$MKT rc=$urc: $(tr '\n' ' ' < "$OUT/G3-update.txt" | cut -c1-500)"
  observe s5 "$FX/proj"
  local amp="notRun"
  [[ -n $amp_bin ]] && amp=$(amp_list after-update)
  key "amp skill list after update: $amp"
  key "cache dir exists at end: $([[ -e $PLUG/cache/$MKT ]] && echo yes || echo no)"
  if cache_absent && has_skill s5 "sm-c1:$SK-a" && [[ $amp == *"smtest=[]"* || $amp == notRun ]]; then
    emit passed -
  else emit failed "cache copy appeared, plugin stopped loading, or Amp saw a canary skill"; fi
}

s_G4() { # files changed by uninstall --scope user|local, in the plan's disable order
  register
  enable_user sm-c1
  enable_proj sm-c2 settings.local.json
  observe load "$FX/proj"
  snapshot "$OUT/snap-control-before"; sleep 3; snapshot "$OUT/snap-control-after"
  local control; control=$(diff_snapshots "$OUT/snap-control-before" "$OUT/snap-control-after")
  key "control (no-op, 3s) diff: $control"
  local first; first=$(wc -l < "$OUT/uninstall-log.jsonl" | tr -d ' ')
  # plan order: remove the enabledPlugins key first, then uninstall
  json_edit "$FX/proj/.claude/settings.local.json" del "sm-c2@$MKT"
  if python3 -c 'import json,sys; o=json.load(open(sys.argv[1])); sys.exit(0 if any(r["scope"]=="local" for v in o["installRecords"].values() for r in v) else 1)' "$OUT/obs-G4-load.json"; then
    uninstall sm-c2 local "$FX/proj"
  else
    key "no local install record was written by the -p session; uninstall --scope local run anyway"
    uninstall sm-c2 local "$FX/proj"
  fi
  disable_user sm-c1
  uninstall sm-c1 user "$FX"
  observe after "$FX/proj"
  # out-of-order variant (observation only): uninstall while the key is still set
  enable_user sm-c1
  observe reenabled "$FX/proj"
  local ordered_end; ordered_end=$(wc -l < "$OUT/uninstall-log.jsonl" | tr -d ' ')
  uninstall sm-c1 user "$FX"
  key "out-of-order variant: enabledPlugins after uninstall-with-key-set: $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("enabledPlugins",{}).get(sys.argv[2]))' "$SETTINGS" "sm-c1@$MKT")"
  local verdict
  verdict=$(python3 - "$OUT/uninstall-log.jsonl" "$HOME" "$FX" "$control" "$first" "$ordered_end" <<'PY2'
import json, sys
home, fx = sys.argv[2], sys.argv[3]
noise = set(sum(json.loads(sys.argv[4]).values(), []))
first, end = int(sys.argv[5]), int(sys.argv[6])
allowed = {home + "/.claude/plugins/installed_plugins.json"}
entries = [json.loads(l) for l in open(sys.argv[1])]
def summarize(es):
    changed = sorted({p for e in es for paths in e["diff"].values() for p in paths})
    return {"calls": [f'{e["plugin"]} --scope {e["scope"]} rc={e["exitCode"]}' for e in es],
            "changedFiles": changed,
            "outsideAllowedAndNoise": [p for p in changed if p not in allowed and p not in noise],
            "fixtureTouched": [p for p in changed if p.startswith(fx)]}
ordered = summarize(entries[first:end])
print(json.dumps({"planOrder": ordered, "outOfOrderVariant": summarize(entries[end:]),
                  "earlierInRun": summarize(entries[:first]), "allowed": sorted(allowed),
                  "controlNoise": sorted(noise)}))
PY2
)
  key "uninstall changes: $verdict"
  if python3 -c 'import json,sys; v=json.loads(sys.argv[1]); o=v["planOrder"]; e=v["earlierInRun"]; sys.exit(0 if not o["outsideAllowedAndNoise"] and not o["fixtureTouched"] and not e["outsideAllowedAndNoise"] and not e["fixtureTouched"] else 1)' "$verdict"; then
    emit passed - "$verdict"
  else emit failed "uninstall in plan order changed files outside installed_plugins.json, or touched the fixture" "$verdict"; fi
}

overall=0
for scenario in "${scenarios[@]}"; do
  build_fixture
  rc=0
  ( set -euo pipefail; "s_$scenario" ) || rc=$?
  if [[ ! -f $OUT/$scenario.emitted ]]; then
    emit failed "script error in scenario (exit $rc)"
  fi
  grep -q '"result": "failed"' "$evidence_dir/claude-code-$version_short-$scenario-$(date -u +%Y-%m-%d).json" && overall=1
  cleanup_state
  verify_clean > "$OUT/verify-$scenario.txt" || { cat "$OUT/verify-$scenario.txt" >&2; echo "cleanup after $scenario not verified; stopping" >&2; exit 70; }
done
exit $overall

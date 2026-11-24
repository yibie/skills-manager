#!/usr/bin/env bash
# Pi native-route canary (spec §7.1 rows 2a, 2b, 2c, 3). Zero LLM calls.
# Observes skills through Pi's own DefaultResourceLoader with PI_OFFLINE=1, a fake HOME and a
# fake agent dir inside a fresh fixture. Never runs `pi install` and never reads or writes
# the real ~/.pi/agent files (they are only hashed by the safety guard).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/route-common.sh
source "$here/lib/route-common.sh"

nsr_require node python3 shasum uuidgen
pi_install=$NSR_REAL_HOME/.pi/agent/install
[[ -r $pi_install/current-version ]] || nsr_die "Pi managed install not found under $pi_install" 69
pi_version=$(head -n 1 "$pi_install/current-version" | tr -d '[:space:]')
pi_dist=$pi_install/releases/$pi_version/node_modules/@earendil-works/pi-coding-agent/dist/index.js
[[ -f $pi_dist ]] || nsr_die "Pi dist not found: $pi_dist" 69
if [[ ${1:-} == --version ]]; then
  echo "$pi_version"
  exit 0
fi
[[ $# -le 1 ]] || nsr_die "usage: $0 [--version | <evidence-dir>]" 64
NSR_EVIDENCE_DIR=${1:-$here/evidence}
method="Pi DefaultResourceLoader + SettingsManager + ProjectTrustStore from $pi_version dist, PI_OFFLINE=1, fixture HOME and PI_CODING_AGENT_DIR"

nsr_unset_prefix PI_
nsr_guard_start
trap nsr_finish EXIT

nsr_make_fixture pi
F=$NSR_FIXTURE
nonce=$(nsr_nonce)
tag=nsr${nonce:0:10}
a=$tag-a b=$tag-b c=$tag-c p=$tag-p
for n in a b c p; do
  name=${!n}
  nsr_make_skill "$name" "NSR_${nonce}_$(echo "$n" | tr 'a-z' 'A-Z')"
done
slug=sm-$tag
pslug=sm-$tag-proj
nsr_make_collection "$slug" "$a" "$b"
nsr_make_collection "$pslug" "$p"
col=$F/sm/collections/$slug
pcol=$F/sm/collections/$pslug

export HOME=$F/home
export PI_CODING_AGENT_DIR=$HOME/.pi/agent
export PI_OFFLINE=1
agent=$PI_CODING_AGENT_DIR
mkdir -p "$agent" "$F/out"
ln -s "$F/sm" "$HOME/smroot"
probe_id=pi-$tag

settings() { printf '%s\n' "$1" > "$agent/settings.json"; }
trust() { printf '%s\n' "$1" > "$agent/trust.json"; }
probe() { # probe <cwd> <label> >> lines
  local err=$F/out/stderr.txt rc=0
  echo "PROBE $2 cwd=$1"
  (cd "$1" && node "$here/lib/pi-probe.mjs" "$pi_dist" "$1" "$tag") 2> "$err" || rc=$?
  ((rc == 0)) || echo "PROBE_EXIT $rc"
  if [[ -s $err ]]; then sed 's/^/STDERR /' "$err"; else echo "STDERR none"; fi
}
has() { grep -q -- "$2" "$1"; }

# 2a: packages entry written directly (no `pi install`), absolute and ~ forms; the
# `skills` key also accepts the Collection's skills directory.
started=$(nsr_utc_now); out=$F/out/2a.txt
mkdir -p "$F/proj-empty"
settings "{\"packages\":[\"$col\"]}"
{ echo "HOME $HOME (fixture HOME; ~ in settings resolves here, ~/smroot -> $F/sm)"; echo "SETTINGS $(cat "$agent/settings.json")"; probe "$F/proj-empty" absolute; } > "$out.abs"
settings '{"packages":["~/smroot/collections/'"$slug"'"]}'
{ echo "SETTINGS $(cat "$agent/settings.json")"; probe "$F/proj-empty" tilde; } > "$out.tilde"
settings "{\"skills\":[\"$col/skills\"]}"
{ echo "SETTINGS $(cat "$agent/settings.json")"; probe "$F/proj-empty" skills-key; } > "$out.skills"
cat "$out.abs" "$out.tilde" "$out.skills" > "$out"
result=failed reason="expected $a and $b with origin=package for packages entries and listed for the skills key"
if has "$out.abs" "SKILL $a origin=package" && has "$out.abs" "SKILL $b origin=package" &&
  has "$out.tilde" "SKILL $a origin=package" && has "$out.tilde" "SKILL $b origin=package" &&
  has "$out.skills" "SKILL $a " && has "$out.skills" "SKILL $b "; then
  result=passed reason=-
fi
nsr_evidence pi "$pi_version" 2a-packages-absolute-and-tilde "$probe_id" "$started" "$result" "$reason" "$method" "$out"

# 2b: member add/remove changes only links; settings bytes stay the same.
started=$(nsr_utc_now); out=$F/out/2b.txt
settings "{\"packages\":[\"$col\"]}"
before=$(nsr_sha "$agent/settings.json")
{ echo "SETTINGS sha256=$before"; probe "$F/proj-empty" before-change; } > "$out.1"
nsr_add_member "$slug" "$c"
nsr_remove_member "$slug" "$b"
after=$(nsr_sha "$agent/settings.json")
{ echo "MEMBERS added $c removed $b"; probe "$F/proj-empty" after-change; echo "SETTINGS sha256=$after unchanged=$([[ $before == "$after" ]] && echo yes || echo no)"; } > "$out.2"
cat "$out.1" "$out.2" > "$out"
result=failed reason="expected {a,b} then {a,c} without $b and identical settings bytes"
if has "$out.1" "SKILL $a " && has "$out.1" "SKILL $b " && ! has "$out.1" "SKILL $c " &&
  has "$out.2" "SKILL $a " && has "$out.2" "SKILL $c " && ! has "$out.2" "SKILL $b " &&
  [[ $before == "$after" ]]; then
  result=passed reason=-
fi
nsr_evidence pi "$pi_version" 2b-member-change-no-settings-change "$probe_id" "$started" "$result" "$reason" "$method" "$out"
nsr_add_member "$slug" "$b"
nsr_remove_member "$slug" "$c"

# 2c: a project .pi/settings.json packages entry loads only when trust.json trusts the project.
started=$(nsr_utc_now); out=$F/out/2c.txt
proj=$F/proj-gate
mkdir -p "$proj/.pi"
printf '%s\n' "{\"packages\":[\"$pcol\"]}" > "$proj/.pi/settings.json"
settings '{"packages":[]}'
{
  echo "PROJECT_SETTINGS $(cat "$proj/.pi/settings.json")"
  trust "{\"$proj\": true}"; echo "TRUST_FILE $(cat "$agent/trust.json")"; probe "$proj" trusted
} > "$out.t"
{
  trust "{\"$proj\": false}"; echo "TRUST_FILE $(cat "$agent/trust.json")"; probe "$proj" untrusted
} > "$out.u"
{
  rm -f "$agent/trust.json"; echo "TRUST_FILE absent"; probe "$proj" no-decision
} > "$out.n"
cat "$out.t" "$out.u" "$out.n" > "$out"
result=failed reason="expected $p only when trusted, and no diagnostic or settings error when untrusted"
if has "$out.t" "SKILL $p origin=package" &&
  ! has "$out.u" "SKILL $p " && has "$out.u" "diagnostics=0 settingsErrors=0" && has "$out.u" "STDERR none" &&
  ! has "$out.n" "SKILL $p " && has "$out.n" "diagnostics=0 settingsErrors=0" && has "$out.n" "STDERR none"; then
  result=passed reason=-
fi
echo "NOTE untrusted project settings are ignored silently: no diagnostic, no settings error, nothing on stderr" >> "$out"
echo "NOTE no-decision is the state before Pi's interactive trust prompt; main.js starts it untrusted" >> "$out"
nsr_evidence pi "$pi_version" 2c-project-trust-gate "$probe_id" "$started" "$result" "$reason" "$method" "$out"

# 2c (disable form, spec §4.2): project {"source": <same path, trailing slash>, "skills": []}
# hides a global Collection only when the project is trusted.
started=$(nsr_utc_now); out=$F/out/2c-disable.txt
proj=$F/proj-disable
mkdir -p "$proj/.pi"
printf '%s\n' "{\"packages\":[{\"source\":\"$col/\",\"skills\":[]}]}" > "$proj/.pi/settings.json"
settings "{\"packages\":[\"$col\"]}"
{
  echo "GLOBAL_SETTINGS $(cat "$agent/settings.json")"
  echo "PROJECT_SETTINGS $(cat "$proj/.pi/settings.json")"
  trust "{\"$proj\": true}"; probe "$proj" trusted
} > "$out.t"
{ trust "{\"$proj\": false}"; probe "$proj" untrusted; } > "$out.u"
cat "$out.t" "$out.u" > "$out"
result=failed reason="expected $a and $b hidden when trusted and visible when untrusted"
if ! has "$out.t" "SKILL $a " && ! has "$out.t" "SKILL $b " &&
  has "$out.u" "SKILL $a " && has "$out.u" "SKILL $b "; then
  result=passed reason=-
fi
nsr_evidence pi "$pi_version" 2c-project-disables-global "$probe_id" "$started" "$result" "$reason" "$method" "$out"
rm -f "$agent/trust.json"

# 3: the Collection directory carries both a Claude Code plugin manifest and a Pi package.json.
started=$(nsr_utc_now); out=$F/out/3.txt
settings "{\"packages\":[\"$col\"]}"
{
  echo "PLUGIN_JSON $(cat "$col/.claude-plugin/plugin.json")"
  echo "PACKAGE_JSON $(cat "$col/package.json")"
  probe "$F/proj-empty" dual-manifest
} > "$out"
result=failed reason="expected $a and $b with origin=package from a directory that also has .claude-plugin/plugin.json"
if has "$out" "SKILL $a origin=package" && has "$out" "SKILL $b origin=package" &&
  [[ -f $col/.claude-plugin/plugin.json ]]; then
  result=passed reason=-
fi
nsr_evidence pi "$pi_version" 3-plugin-and-package-dir "$probe_id" "$started" "$result" "$reason" "$method" "$out"

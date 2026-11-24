#!/usr/bin/env bash
# Amp native-route canary (spec §7.1 row 2d, §4.2 Amp row). Zero LLM calls.
# Observes skills with `amp --settings-file <fixture file> skill list --json` under `script`
# from fixture project directories. Amp needs the real HOME for its login, so the fixture
# settings file stands in for ~/.config/amp/settings.json; the real file is never written
# (the safety guard hashes it).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/route-common.sh
source "$here/lib/route-common.sh"

nsr_require python3 shasum uuidgen script
amp_bin=$(command -v amp || true)
[[ -n $amp_bin ]] || nsr_die "amp executable not found" 69
timeout_bin=$(command -v gtimeout || command -v timeout || true)
[[ -n $timeout_bin ]] || nsr_die "timeout or gtimeout is required" 69
if [[ ${1:-} == --version ]]; then
  exec "$amp_bin" --version
fi
[[ $# -le 1 ]] || nsr_die "usage: $0 [--version | <evidence-dir>]" 64
NSR_EVIDENCE_DIR=${1:-$here/evidence}
amp_version=$("$amp_bin" --version | head -n 1 | cut -d' ' -f1)
method="script -q /dev/null amp --settings-file <fixture>/amp-user.json skill list --json, real HOME, fixture cwd"

# Keep only Amp's login variables; drop any other AMP_* override.
amp_keep_key=${AMP_API_KEY-} amp_keep_url=${AMP_URL-}
nsr_unset_prefix AMP_
[[ -z $amp_keep_key ]] || export AMP_API_KEY=$amp_keep_key
[[ -z $amp_keep_url ]] || export AMP_URL=$amp_keep_url
nsr_guard_start
trap nsr_finish EXIT

nsr_make_fixture amp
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
user_settings=$F/amp-user.json
mkdir -p "$F/out" "$F/proj-empty" "$F/proj-override"
probe_id=amp-$tag
login_missing=0

list() { # list <cwd> <label>
  local raw=$F/out/raw-$2.txt rc=0
  echo "PROBE $2 cwd=$1 userSettings=$(cat "$user_settings")"
  (cd "$1" && "$timeout_bin" 120 script -q /dev/null "$amp_bin" --settings-file "$user_settings" skill list --json < /dev/null > "$raw" 2>&1) || rc=$?
  ((rc == 0)) || echo "AMP_EXIT $rc"
  python3 -I "$here/lib/amp-filter.py" "$raw" "$tag" || {
    [[ $? == 3 ]] && login_missing=1
    true
  }
}
has() { grep -q -- "$2" "$1"; }
verdict() { # verdict <ok?> <reason>
  if ((login_missing)); then
    result=notRun reason=amp-login-required
  elif [[ $1 == yes ]]; then
    result=passed reason=-
  else
    result=failed reason=$2
  fi
}

# User-level amp.skills.path loads the Collection's skills directory as custom-path.
started=$(nsr_utc_now); out=$F/out/user.txt
printf '%s\n' "{\"amp.skills.path\":\"$col/skills\"}" > "$user_settings"
list "$F/proj-empty" user-path > "$out"
ok=no
has "$out" "SKILL $a source=custom-path" && has "$out" "SKILL $b source=custom-path" && ok=yes
verdict $ok "expected $a and $b with source=custom-path"
nsr_evidence amp "$amp_version" user-skills-path-custom-path "$probe_id" "$started" "$result" "$reason" "$method" "$out"

# 2d: member add/remove changes only links; settings bytes stay the same.
started=$(nsr_utc_now); out=$F/out/2d.txt
before=$(nsr_sha "$user_settings")
{ echo "SETTINGS sha256=$before"; list "$F/proj-empty" before-change; } > "$out.1"
nsr_add_member "$slug" "$c"
nsr_remove_member "$slug" "$b"
after=$(nsr_sha "$user_settings")
{ echo "MEMBERS added $c removed $b"; list "$F/proj-empty" after-change; echo "SETTINGS sha256=$after unchanged=$([[ $before == "$after" ]] && echo yes || echo no)"; } > "$out.2"
cat "$out.1" "$out.2" > "$out"
ok=no
if has "$out.1" "SKILL $a " && has "$out.1" "SKILL $b " && ! has "$out.1" "SKILL $c " &&
  has "$out.2" "SKILL $a " && has "$out.2" "SKILL $c " && ! has "$out.2" "SKILL $b " &&
  [[ $before == "$after" ]]; then
  ok=yes
fi
verdict $ok "expected {a,b} then {a,c} without $b and identical settings bytes"
nsr_evidence amp "$amp_version" 2d-member-change-no-settings-change "$probe_id" "$started" "$result" "$reason" "$method" "$out"
nsr_add_member "$slug" "$b"
nsr_remove_member "$slug" "$c"

# Project .amp/settings.json amp.skills.path replaces the user value; it does not merge.
started=$(nsr_utc_now); out=$F/out/override.txt
proj=$F/proj-override
{
  echo "PROJECT_FILE absent"; list "$proj" no-project-file
} > "$out.1"
mkdir -p "$proj/.amp"
printf '{}\n' > "$proj/.amp/settings.json"
{
  echo "PROJECT_FILE $(cat "$proj/.amp/settings.json")"; list "$proj" project-file-without-key
} > "$out.2"
printf '%s\n' "{\"amp.skills.path\":\"$pcol/skills\"}" > "$proj/.amp/settings.json"
{
  echo "PROJECT_FILE $(cat "$proj/.amp/settings.json")"; list "$proj" project-file-with-key
} > "$out.3"
cat "$out.1" "$out.2" "$out.3" > "$out"
ok=no
if has "$out.1" "SKILL $a " && has "$out.1" "SKILL $b " && ! has "$out.1" "SKILL $p " &&
  has "$out.2" "SKILL $a " && has "$out.2" "SKILL $b " && ! has "$out.2" "SKILL $p " &&
  has "$out.3" "SKILL $p source=custom-path" && ! has "$out.3" "SKILL $a " && ! has "$out.3" "SKILL $b "; then
  ok=yes
fi
verdict $ok "expected user skills without a project key, and only $p when the project sets amp.skills.path"
nsr_evidence amp "$amp_version" project-skills-path-replaces-user "$probe_id" "$started" "$result" "$reason" "$method" "$out"

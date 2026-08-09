#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "usage: $0 <claude-code-cli|codex-cli> <scenario> --output <file>" >&2
  echo "stable scenarios: project-only, user-project-same, user-project-different" >&2
  echo "codex migration scenarios: legacy-only, canonical-legacy-same, canonical-legacy-different" >&2
  exit 64
}

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../.." && pwd)
if [[ ${1:-} == --validate-matrix ]]; then
  python3 - "$repo_root/SkillsManager/Resources/ProjectBindingCompatibility.json" "$repo_root" <<'PY'
import json
from pathlib import Path
import sys

matrix_path = Path(sys.argv[1])
repo_root = Path(sys.argv[2])
matrix = json.loads(matrix_path.read_text(encoding="utf-8"))
assert matrix["schemaVersion"] == 1
assert isinstance(matrix["edges"], list) and matrix["edges"]
required_edge = {"readerID", "surfaceID", "destinationID", "purpose", "status", "documentation", "validations"}
stable_scenarios = {"project-only", "user-project-same", "user-project-different"}
for edge in matrix["edges"]:
    assert required_edge <= edge.keys(), edge
    assert edge["purpose"] in {"stableQualification", "migrationImpact"}
    if edge["purpose"] == "stableQualification":
        documentation = edge["documentation"]
        assert documentation is not None
        assert {"sourceURL", "section", "verifiedAt", "verbatimEvidence", "minimumCapabilityVersion"} <= documentation.keys()
    else:
        assert edge["status"] != "validated"
    for validation in edge["validations"]:
        files = validation.get("evidenceFiles", [validation.get("evidenceFile")])
        assert files and all(files)
        assert all((repo_root / file).is_file() for file in files)
        evidence = [json.loads((repo_root / file).read_text(encoding="utf-8")) for file in files]
        assert all(item["readerID"] == edge["readerID"] for item in evidence)
        assert all(item["surfaceID"] == edge["surfaceID"] for item in evidence)
        assert all(item["purpose"] == edge["purpose"] for item in evidence)
        assert all(item["readerVersion"] == validation["readerVersion"] for item in evidence)
        scenario_ids = {item["scenarioID"] for item in validation["scenarios"]}
        if validation["result"] == "passed":
            assert all(item["result"] == "passed" for item in evidence)
            assert scenario_ids == {item["scenarioID"] for item in evidence}
        else:
            assert all(item["result"] == validation["result"] for item in evidence)
        if edge["status"] == "validated":
            assert validation["result"] == "passed"
            assert stable_scenarios <= scenario_ids
inventories = matrix.get("migrationReaderInventories", [])
assert inventories
assert len({item["destinationID"] for item in inventories}) == len(inventories)
for inventory in inventories:
    assert inventory["readers"]
    assert len({item["readerID"] for item in inventory["readers"]}) == len(inventory["readers"])
    for reader in inventory["readers"]:
        assert reader["displayName"]
        assert reader["evidenceKind"] in {"documented", "versionedCanary"}
        if reader["evidenceKind"] == "documented":
            documentation = reader["documentation"]
            assert documentation is not None
            assert {"sourceURL", "section", "verifiedAt", "verbatimEvidence", "minimumCapabilityVersion"} <= documentation.keys()
        else:
            assert reader["surfaceID"]
            assert any(
                edge["readerID"] == reader["readerID"]
                and edge["surfaceID"] == reader["surfaceID"]
                and edge["destinationID"] == inventory["destinationID"]
                and edge["purpose"] == "migrationImpact"
                for edge in matrix["edges"]
            )
print(f"validated {len(matrix['edges'])} compatibility edges and {len(inventories)} migration Reader inventories")
PY
  exit
fi

[[ $# -eq 4 && $3 == "--output" ]] || usage
reader=$1
scenario=$2
output_file=$4
case "$reader" in
  claude-code-cli) reader_id=claude-code ;;
  codex-cli) reader_id=codex ;;
  *) usage ;;
esac
case "$scenario" in
  project-only|user-project-same|user-project-different) purpose=stableQualification ;;
  legacy-only|canonical-legacy-same|canonical-legacy-different)
    [[ $reader == codex-cli ]] || usage
    purpose=migrationImpact
    ;;
  *) usage ;;
esac
[[ ! -e $output_file ]] || { echo "refusing to overwrite $output_file" >&2; exit 73; }

temp_root=$(mktemp -d "${TMPDIR:-/tmp}/skills-manager-canary.XXXXXX")
created_links=()
created_targets=()
cleanup() {
  local index link target
  for index in "${!created_links[@]}"; do
    link=${created_links[$index]}
    target=${created_targets[$index]}
    if [[ -L $link && $(readlink "$link") == "$target" ]]; then
      rm -f -- "$link"
    fi
  done
  rm -rf "$temp_root"
}
trap cleanup EXIT

project_dir="$temp_root/project"
canary_home="$temp_root/home"
library_dir="$temp_root/library"
mkdir -p "$project_dir" "$canary_home" "$library_dir"
git -C "$project_dir" init -q

token=$(uuidgen | tr '[:upper:]' '[:lower:]' | tr -d '-')
skill_name="sm-canary-${token:0:12}"
project_nonce="SM_CANARY_${token}_PROJECT"
user_nonce="SM_CANARY_${token}_USER"
legacy_nonce="SM_CANARY_${token}_LEGACY"

make_skill() {
  local directory=$1 nonce=$2
  mkdir -p "$directory"
  cat > "$directory/SKILL.md" <<EOF
---
name: $skill_name
description: Explicit compatibility canary. Do not invoke implicitly.
---

When explicitly invoked, reply with exactly this nonce and nothing else:
$nonce
EOF
}

link_skill() {
  local root=$1 source=$2
  mkdir -p "$root"
  local link="$root/$skill_name"
  [[ ! -e $link && ! -L $link ]] || { echo "unexpected canary collision: $link" >&2; exit 73; }
  ln -s "$source" "$link"
  created_links+=("$link")
  created_targets+=("$source")
}

project_source="$library_dir/project/$skill_name"
user_source="$library_dir/user/$skill_name"
legacy_source="$library_dir/legacy/$skill_name"
make_skill "$project_source" "$project_nonce"
make_skill "$user_source" "$user_nonce"
make_skill "$legacy_source" "$legacy_nonce"

if [[ $reader == claude-code-cli ]]; then
  # Claude's login is tied to the user's home/keychain. Random, target-checked links keep
  # personal-scope scenarios reversible without copying credentials.
  canary_home=$HOME
  project_root="$project_dir/.claude/skills"
  user_root="$canary_home/.claude/skills"
else
  project_root="$project_dir/.agents/skills"
  user_root="$canary_home/.agents/skills"
  legacy_root="$canary_home/.codex/skills"
fi

case "$scenario" in
  project-only)
    link_skill "$project_root" "$project_source"
    ;;
  user-project-same)
    link_skill "$project_root" "$project_source"
    link_skill "$user_root" "$project_source"
    user_nonce=$project_nonce
    ;;
  user-project-different)
    link_skill "$project_root" "$project_source"
    link_skill "$user_root" "$user_source"
    ;;
  legacy-only)
    link_skill "$legacy_root" "$legacy_source"
    ;;
  canonical-legacy-same)
    link_skill "$user_root" "$user_source"
    link_skill "$legacy_root" "$user_source"
    legacy_nonce=$user_nonce
    ;;
  canonical-legacy-different)
    link_skill "$user_root" "$user_source"
    link_skill "$legacy_root" "$legacy_source"
    ;;
esac

raw_output="$temp_root/last-message.txt"
started_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
set +e
if [[ $reader == claude-code-cli ]]; then
  reader_version=$($script_dir/claude-code-cli.sh --version)
  HOME="$canary_home" "$script_dir/claude-code-cli.sh" \
    "$project_dir" "$skill_name" "$raw_output"
else
  reader_version=$($script_dir/codex-cli.sh --version)
  real_codex_home=${CODEX_HOME:-$HOME/.codex}
  isolated_codex_home="$canary_home/.codex"
  mkdir -p "$isolated_codex_home"
  if [[ -f $real_codex_home/auth.json ]]; then
    ln -s "$real_codex_home/auth.json" "$isolated_codex_home/auth.json"
  fi
  HOME="$canary_home" CODEX_HOME="$isolated_codex_home" \
    "$script_dir/codex-cli.sh" "$project_dir" "$skill_name" "$raw_output"
fi
command_exit_code=$?
set -e
tested_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
verbatim_output=$(test -f "$raw_output" && cat "$raw_output" || true)

observed_source=none
if [[ $scenario == user-project-same && $verbatim_output == *"$project_nonce"* ]]; then
  observed_source=sharedProjectUser
elif [[ $scenario == canonical-legacy-same && $verbatim_output == *"$user_nonce"* ]]; then
  observed_source=sharedCanonicalLegacy
else
  if [[ $verbatim_output == *"$project_nonce"* ]]; then observed_source=project; fi
  if [[ $verbatim_output == *"$user_nonce"* ]]; then observed_source=user; fi
  if [[ $verbatim_output == *"$legacy_nonce"* ]]; then observed_source=legacy; fi
fi

result=failed
if [[ $command_exit_code -ne 0 ]]; then
  result=notRun
elif [[ $scenario == legacy-only && $observed_source == none ]]; then
  result=legacyNotDiscovered
elif [[ $observed_source != none ]]; then
  result=passed
fi

mkdir -p "$(dirname "$output_file")"
if [[ $reader == claude-code-cli ]]; then
  invocation="/$skill_name"
  project_destination=.claude/skills
  user_destination='~/.claude/skills'
else
  invocation="\$$skill_name"
  project_destination=.agents/skills
  user_destination='~/.agents/skills'
fi
legacy_destination='~/.codex/skills'
symlink_result=notObserved
[[ $observed_source != none ]] && symlink_result=followed
discovery_behavior=notObserved
[[ $observed_source != none ]] && discovery_behavior=discoveredAndInvoked
duplicate_discovery=notApplicable
case "$scenario" in
  user-project-same|user-project-different|canonical-legacy-same|canonical-legacy-different)
    duplicate_discovery=unverified
    ;;
esac

READER_ID="$reader_id" SURFACE_ID="$reader" READER_VERSION="$reader_version" PURPOSE="$purpose" \
SCENARIO_ID="$scenario" SKILL_NAME="$skill_name" STARTED_AT="$started_at" \
TESTED_AT="$tested_at" COMMAND_EXIT_CODE="$command_exit_code" RESULT="$result" \
OBSERVED_SOURCE="$observed_source" PROJECT_NONCE="$project_nonce" \
USER_NONCE="$user_nonce" LEGACY_NONCE="$legacy_nonce" RAW_OUTPUT="$verbatim_output" \
INVOCATION="$invocation" PROJECT_DESTINATION="$project_destination" \
USER_DESTINATION="$user_destination" LEGACY_DESTINATION="$legacy_destination" \
SYMLINK_RESULT="$symlink_result" DUPLICATE_DISCOVERY="$duplicate_discovery" \
DISCOVERY_BEHAVIOR="$discovery_behavior" \
python3 - "$output_file" <<'PY'
import json
import os
import sys

record = {
    "schemaVersion": 1,
    "readerID": os.environ["READER_ID"],
    "readerVersion": os.environ["READER_VERSION"],
    "surfaceID": os.environ["SURFACE_ID"],
    "purpose": os.environ["PURPOSE"],
    "scenarioID": os.environ["SCENARIO_ID"],
    "probeID": os.environ["SKILL_NAME"],
    "skillName": os.environ["SKILL_NAME"],
    "startedAt": os.environ["STARTED_AT"],
    "testedAt": os.environ["TESTED_AT"],
    "commandExitCode": int(os.environ["COMMAND_EXIT_CODE"]),
    "result": os.environ["RESULT"],
    "symlinkResult": os.environ["SYMLINK_RESULT"],
    "discoveryBehavior": os.environ["DISCOVERY_BEHAVIOR"],
    "invocation": os.environ["INVOCATION"],
    "invocationBehavior": os.environ["OBSERVED_SOURCE"],
    "duplicateDiscovery": os.environ["DUPLICATE_DISCOVERY"],
    "observedSource": os.environ["OBSERVED_SOURCE"],
    "destinations": {
        "project": os.environ["PROJECT_DESTINATION"],
        "user": os.environ["USER_DESTINATION"],
        "legacy": os.environ["LEGACY_DESTINATION"],
    },
    "expectedNonces": {
        "project": os.environ["PROJECT_NONCE"],
        "user": os.environ["USER_NONCE"],
        "legacy": os.environ["LEGACY_NONCE"],
    },
    "verbatimOutput": os.environ["RAW_OUTPUT"],
}
with open(sys.argv[1], "x", encoding="utf-8") as handle:
    json.dump(record, handle, ensure_ascii=False, indent=2)
    handle.write("\n")
PY

echo "$output_file: $result ($observed_source)"
[[ $result == passed || $result == legacyNotDiscovered ]]

#!/usr/bin/env bash
# Entry point for the native skill route canaries (central skill store, Phase 1 Task 0).
#
#   run-canary.sh <claude-code|pi|amp|opencode> [script args...]   run one harness script
#   run-canary.sh --build-matrix                                    rewrite the Resources matrix
#   run-canary.sh --validate-matrix                                 check matrix against evidence
#
# The matrix (SkillsManager/Resources/NativeSkillRouteCompatibility.json) is derived from the
# evidence files. A harness route is "validated" only when every required scenario for that
# harness has a passing evidence file for the same reader version.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../../.." && pwd)
matrix_file="$repo_root/SkillsManager/Resources/NativeSkillRouteCompatibility.json"

usage() {
  echo "usage: $0 <claude-code|pi|amp|opencode> [args...]" >&2
  echo "       $0 --build-matrix | --validate-matrix" >&2
  exit 64
}

[[ $# -ge 1 ]] || usage

matrix_tool() {
  python3 - "$1" "$repo_root" "$matrix_file" <<'PY'
import glob
import json
import sys
from pathlib import Path

mode, repo_root, matrix_path = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
evidence_dir = repo_root / "Tests/Compatibility/NativeSkillRoutes/evidence"

# Required scenarios per harness. Scenario IDs are the prefixes used in evidence file names;
# they map to spec 2026-11-23-central-skill-store-design.md §7.1 rows and plan Task 0 gates.
REQUIRED = {
    "claude-code": ["1a", "1b", "1c", "1d", "1e", "1f", "1g", "1h", "1i", "4",
                    "G1", "G2", "G3", "G4"],
    "pi": ["2a", "2b", "2c-project-trust-gate", "2c-project-disables-global", "3"],
    "amp": ["user-skills-path", "2d", "project-skills-path-replaces-user"],
    "opencode": ["5a", "5b", "5c", "5d", "5e", "5f-jsonc", "5f-malformed"],
}
ROUTES = {
    "claude-code": "Local marketplace at ~/.skills-manager; enable via enabledPlugins only; never plugin install",
    "pi": "settings.json packages entry with the absolute Collection path; never pi install",
    "amp": "amp.skills.path entry <root>/collections/<slug>/skills; project value replaces user value",
    "opencode": "opencode.json(c) skills array entry <root>/collections/<slug>/skills; never run opencode",
}

def matches(scenario, required):
    return scenario == required or scenario.startswith(required + "-")

def load_evidence():
    records = []
    for file in sorted(glob.glob(str(evidence_dir / "*.json"))):
        data = json.loads(Path(file).read_text(encoding="utf-8"))
        data["_file"] = str(Path(file).relative_to(repo_root))
        records.append(data)
    return records

def build(records):
    harnesses = []
    for harness, required in REQUIRED.items():
        own = [r for r in records if r["harness"] == harness]
        versions = sorted({r["readerVersion"] for r in own})
        validations = []
        for version in versions:
            scenarios = []
            for req in required:
                hits = [r for r in own if r["readerVersion"] == version and matches(r["scenario"], req)]
                scenarios.append({
                    "scenarioID": req,
                    "result": hits[-1]["result"] if hits else "notRun",
                    "evidenceFiles": [h["_file"] for h in hits],
                })
            passed = all(s["result"] == "passed" for s in scenarios)
            validations.append({
                "readerVersion": version,
                "testedAt": max(r["testedAt"] for r in own if r["readerVersion"] == version),
                "result": "passed" if passed else "failed",
                "scenarios": scenarios,
            })
        status = "validated" if any(v["result"] == "passed" for v in validations) else "candidate"
        harnesses.append({
            "harness": harness,
            "route": ROUTES[harness],
            "status": status,
            "validations": validations,
        })
    return {"schemaVersion": 1, "harnesses": harnesses}

def validate(matrix, records):
    assert matrix["schemaVersion"] == 1
    assert {h["harness"] for h in matrix["harnesses"]} == set(REQUIRED)
    for h in matrix["harnesses"]:
        assert h["status"] in {"validated", "candidate"}
        for v in h["validations"]:
            ids = [s["scenarioID"] for s in v["scenarios"]]
            assert ids == REQUIRED[h["harness"]], (h["harness"], ids)
            for s in v["scenarios"]:
                for f in s["evidenceFiles"]:
                    path = repo_root / f
                    assert path.is_file(), f
                    data = json.loads(path.read_text(encoding="utf-8"))
                    assert data["harness"] == h["harness"], f
                    assert data["readerVersion"] == v["readerVersion"], f
                    assert data["result"] == s["result"], f
                    text = path.read_text(encoding="utf-8")
                    assert "/Users/" not in text and "/private/var/folders" not in text, f"personal path in {f}"
            if v["result"] == "passed":
                assert all(s["result"] == "passed" and s["evidenceFiles"] for s in v["scenarios"])
        if h["status"] == "validated":
            assert any(v["result"] == "passed" for v in h["validations"])
    expected = build(records)
    assert expected == matrix, "matrix is stale; run --build-matrix"

records = load_evidence()
if mode == "build":
    matrix_path.write_text(json.dumps(build(records), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"wrote {matrix_path.relative_to(repo_root)}")
else:
    validate(json.loads(matrix_path.read_text(encoding="utf-8")), records)
    summary = ", ".join(f"{h['harness']}={h['status']}" for h in json.loads(matrix_path.read_text())["harnesses"])
    print(f"validated native skill route matrix: {summary}")
PY
}

case "$1" in
  --build-matrix) matrix_tool build ;;
  --validate-matrix) matrix_tool validate ;;
  claude-code|pi|amp|opencode)
    harness=$1
    shift
    exec "$script_dir/$harness.sh" "$@"
    ;;
  *) usage ;;
esac

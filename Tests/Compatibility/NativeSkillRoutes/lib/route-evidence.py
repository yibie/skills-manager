"""Write one native-route evidence JSON file.

Lines are kept verbatim except for two path substitutions so that the files carry no
machine-specific paths: the fixture root becomes `<fixture>` and the real home becomes `~`.
"""
import argparse
import datetime
import json
import os
import re

parser = argparse.ArgumentParser()
for name in ("out-dir", "harness", "version", "scenario", "probe", "started", "result",
             "reason", "method", "fixture", "home", "lines"):
    parser.add_argument("--" + name, required=True)
args = parser.parse_args()

if args.result not in ("passed", "failed", "notRun"):
    raise SystemExit("result must be passed, failed or notRun")

fixture = args.fixture.rstrip("/")
variants = {fixture, os.path.realpath(fixture)}
for v in list(variants):
    if v.startswith("/private/"):
        variants.add(v[len("/private"):])
    else:
        variants.add("/private" + v)


def scrub(line):
    for v in sorted(variants, key=len, reverse=True):
        line = line.replace(v, "<fixture>")
    home = args.home.rstrip("/")
    return line.replace(home + "/", "~/")


with open(args.lines, encoding="utf-8", errors="replace") as handle:
    lines = [scrub(line.rstrip("\n")) for line in handle if line.strip()]

tested = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
version_slug = re.sub(r"[^A-Za-z0-9.]+", "-", args.version).strip("-")
record = {
    "schemaVersion": 1,
    "harness": args.harness,
    "readerVersion": args.version,
    "scenario": args.scenario,
    "probeID": args.probe,
    "observationMethod": args.method,
    "startedAt": args.started,
    "testedAt": tested,
    "result": args.result,
    "failureReason": None if args.reason in ("", "-") else args.reason,
    "pathSubstitutions": {"<fixture>": "per-run mktemp -d fixture root", "~": "real HOME"},
    "verbatimOutput": lines,
}
os.makedirs(args.out_dir, exist_ok=True)
name = f"{args.harness}-{version_slug}-{args.scenario}-{tested[:10]}.json"
with open(os.path.join(args.out_dir, name), "w", encoding="utf-8") as handle:
    json.dump(record, handle, indent=2, ensure_ascii=False)
    handle.write("\n")

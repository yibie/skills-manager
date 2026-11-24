"""Reduce `amp skill list --json` output to the lines for this run's nonce tag.

usage: python3 -I amp-filter.py <raw-output-file> <tag>
Only skills whose name contains <tag> are printed, so the user's own skill inventory
never reaches an evidence file. Exit 3 when Amp asked for a login, 2 on unparsable output.
"""
import json
import sys

raw_path, tag = sys.argv[1], sys.argv[2]
raw = open(raw_path, encoding="utf-8", errors="replace").read()
if "No API key found" in raw:
    print("AMP_LOGIN_REQUIRED No API key found")
    sys.exit(3)
start = raw.find("{")
try:
    data = json.JSONDecoder().raw_decode(raw[start:])[0] if start >= 0 else None
except ValueError:
    data = None
if not isinstance(data, dict) or not isinstance(data.get("skills"), list):
    print("AMP_UNPARSABLE " + raw.strip().splitlines()[-1][:200] if raw.strip() else "AMP_UNPARSABLE empty")
    sys.exit(2)
matching = [s for s in data["skills"] if tag in s.get("name", "")]
for s in matching:
    print(f"SKILL {s.get('name')} source={s.get('source')} baseDir={s.get('baseDir')} desc={s.get('description')}")
print(f"TOTAL skills={len(data['skills'])} matching={len(matching)}")

"""Reduce an OpenCode `GET /api/skill` response to the lines for this run's nonce tag.

usage: python3 -I opencode-filter.py <response-file> <tag>
Prints one SKILL line per matching skill (id, name, path, last content line) and a TOTAL
line. Exit 2 when the response is not the expected JSON.
"""
import json
import sys

path, tag = sys.argv[1], sys.argv[2]
raw = open(path, encoding="utf-8", errors="replace").read()
try:
    data = json.loads(raw)["data"]
except (ValueError, KeyError, TypeError):
    print("OPENCODE_UNPARSABLE " + raw.strip()[:200])
    sys.exit(2)
matching = [s for s in data if tag in s.get("id", "") or tag in s.get("path", "")]
for s in sorted(matching, key=lambda s: (s.get("id", ""), s.get("path", ""))):
    lines = (s.get("content") or "").strip().splitlines()
    print(f"SKILL {s.get('id')} name={s.get('name')} path={s.get('path')} content={lines[-1] if lines else ''}")
builtin = any(s.get("id") == "opencode" for s in data)
print(f"TOTAL skills={len(data)} matching={len(matching)} builtinOpencodeSkill={'yes' if builtin else 'no'}")

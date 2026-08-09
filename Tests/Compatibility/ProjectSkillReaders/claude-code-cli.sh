#!/usr/bin/env bash
set -euo pipefail

claude_bin=$(command -v claude || true)
[[ -n $claude_bin ]] || { echo "claude executable not found" >&2; exit 69; }
if [[ ${1:-} == --version ]]; then
  exec "$claude_bin" --version
fi
[[ $# -eq 3 ]] || { echo "usage: $0 <project-dir> <skill-name> <output-file>" >&2; exit 64; }

project_dir=$1
skill_name=$2
output_file=$3
timeout_bin=$(command -v gtimeout || command -v timeout || true)
[[ -n $timeout_bin ]] || { echo "timeout or gtimeout is required" >&2; exit 69; }

cd "$project_dir"
"$timeout_bin" 180 "$claude_bin" -p \
  --no-session-persistence \
  --permission-mode dontAsk \
  --tools "" \
  --output-format text \
  "/$skill_name Reply with only the exact nonce from this skill." > "$output_file"

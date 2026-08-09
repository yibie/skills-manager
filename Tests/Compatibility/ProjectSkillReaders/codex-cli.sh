#!/usr/bin/env bash
set -euo pipefail

codex_bin=$(command -v codex || true)
[[ -n $codex_bin ]] || { echo "codex executable not found" >&2; exit 69; }
if [[ ${1:-} == --version ]]; then
  exec "$codex_bin" --version
fi
[[ $# -eq 3 ]] || { echo "usage: $0 <project-dir> <skill-name> <output-file>" >&2; exit 64; }

project_dir=$1
skill_name=$2
output_file=$3
timeout_bin=$(command -v gtimeout || command -v timeout || true)
[[ -n $timeout_bin ]] || { echo "timeout or gtimeout is required" >&2; exit 69; }

"$timeout_bin" 180 "$codex_bin" exec \
  --ephemeral \
  --ignore-user-config \
  --ignore-rules \
  --sandbox read-only \
  --cd "$project_dir" \
  --output-last-message "$output_file" \
  "\$$skill_name Reply with only the exact nonce from this skill."

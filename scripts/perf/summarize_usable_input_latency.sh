#!/bin/zsh
set -euo pipefail

input="${1:-}"
[[ -n "$input" && -f "$input" ]] || {
  echo "usage: $0 <usable-input-latency.jsonl>" >&2
  exit 64
}

jq -se '
  if length == 0 or any(.[];
      (.generation | type != "number") or
      (.paneId | type != "string" or length == 0) or
      (.usableInputLatencyMS | type != "number" or . <= 0)
    ) or ((map(.generation) | unique | length) != length)
  then error("invalid usable-input latency samples")
  else
    (map(.usableInputLatencyMS)) as $samples |
    ($samples | sort) as $sorted |
    {
      usableInputMS: $samples,
      usableInputP95MS: $sorted[((($sorted | length) * 0.95 | ceil) - 1)],
      acceptedGenerationCount: ($samples | length)
    }
  end
' "$input"

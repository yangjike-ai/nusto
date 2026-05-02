// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

enum StatusLineScript {
    static let scriptName = "nusto-statusline"

    static let body: String = #"""
#!/usr/bin/env bash
set -euo pipefail

# Read JSON from stdin
input=$(cat)

# Extract usage windows via jq (Claude provides these in newer schemas).
five_hour_pct=$(jq -r '.subscription.five_hour.used_percentage // empty' <<< "$input")
five_hour_resets=$(jq -r '.subscription.five_hour.resets_at // empty' <<< "$input")
seven_day_pct=$(jq -r '.subscription.seven_day.used_percentage // empty' <<< "$input")
seven_day_resets=$(jq -r '.subscription.seven_day.resets_at // empty' <<< "$input")

# Compose output JSON
out=$(jq -n \
  --argjson fhp "${five_hour_pct:-null}" --arg fhr "${five_hour_resets:-}" \
  --argjson sdp "${seven_day_pct:-null}" --arg sdr "${seven_day_resets:-}" \
  '{
    five_hour:  ($fhp != null ? {used_percentage: $fhp, resets_at: $fhr} : null),
    seven_day:  ($sdp != null ? {used_percentage: $sdp, resets_at: $sdr} : null)
  }')

mkdir -p /tmp
printf '%s\n' "$out" > /tmp/nusto-rl.json

# Print whatever was wrapped (or default text)
wrapped="${_NUSTO_WRAPPED_STATUSLINE:-}"
if [ -n "$wrapped" ]; then
  echo "$input" | bash -c "$wrapped"
else
  printf "Claude · 5h %s%% | 7d %s%%" "${five_hour_pct:-?}" "${seven_day_pct:-?}"
fi
"""#
}

// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

enum StatusLineScript {
    static let scriptName = "nusto-statusline"
    /// Side-car file holding the **original** statusLine command (whatever
    /// was configured before nusto wrapped it — claude-hud, open-island,
    /// a custom user script, etc.). Stashing this in a separate file
    /// instead of an env var sidesteps shell-escaping nightmares for
    /// commands that contain single quotes (claude-hud's command does).
    static let wrappedScriptName = "nusto-statusline.wrapped.sh"

    static let body: String = #"""
#!/usr/bin/env bash
set -euo pipefail

# Read JSON from stdin
input=$(cat)

# Emit a StatusLine event line so nusto's listener can mark this pane
# as a claudeCode session even if process detection missed it (claude
# installed via nvm / fnm / volta runs as `node` and L1's basename
# match doesn't fire). TTY resolution mirrors nusto-claude-hook —
# walks up the parent chain looking for a controlling tty since
# claude pipes our stdin and setsid()s us.
resolve_tty() {
    local pid=$$
    local depth=0
    while [ "$depth" -lt 8 ] && [ -n "$pid" ] && [ "$pid" != "1" ]; do
        local t
        t=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' \n' || true)
        case "$t" in
            ttys*) printf '/dev/%s' "$t"; return 0 ;;
        esac
        pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' \n' || true)
        depth=$((depth + 1))
    done
    return 1
}
TTY=$(resolve_tty || true)
if [ -n "$TTY" ]; then
    printf '{"event":"StatusLine","ts":%s,"tty":"%s","payload":{}}\n' \
        "$(date -u +%s)" "$TTY" \
        >> /tmp/nusto-cc-events.jsonl 2>/dev/null || true
fi

# Extract usage windows via jq. Claude code v2 ships these under
# `.rate_limits.*` (resets_at = epoch seconds). Older / alternative
# schemas use `.subscription.*` (resets_at = ISO string). We try both
# so we work across versions; the Swift reader normalises either form.
five_hour_pct=$(jq -r '.rate_limits.five_hour.used_percentage // .subscription.five_hour.used_percentage // empty' <<< "$input")
five_hour_resets=$(jq -r '.rate_limits.five_hour.resets_at // .subscription.five_hour.resets_at // empty' <<< "$input")
seven_day_pct=$(jq -r '.rate_limits.seven_day.used_percentage // .subscription.seven_day.used_percentage // empty' <<< "$input")
seven_day_resets=$(jq -r '.rate_limits.seven_day.resets_at // .subscription.seven_day.resets_at // empty' <<< "$input")

# Compose output JSON. jq has no C-style `? :` ternary — use if/then/else/end.
out=$(jq -n \
  --argjson fhp "${five_hour_pct:-null}" --arg fhr "${five_hour_resets:-}" \
  --argjson sdp "${seven_day_pct:-null}" --arg sdr "${seven_day_resets:-}" \
  '{
    five_hour:  (if $fhp != null then {used_percentage: $fhp, resets_at: $fhr} else null end),
    seven_day:  (if $sdp != null then {used_percentage: $sdp, resets_at: $sdr} else null end)
  }')

mkdir -p /tmp
printf '%s\n' "$out" > /tmp/nusto-rl.json

# Forward the original stdin to the upstream statusLine command (claude-hud,
# open-island, etc.) if one was wrapped. Sourced from a side-car file rather
# than an env var so commands containing single quotes survive intact.
#
# Capture upstream stdout instead of streaming it so a failing upstream
# (e.g. claude-hud uninstalled while nusto was still wrapping it) doesn't
# leave a half-rendered line and tank the whole pipeline under pipefail.
# `|| upstream_out=""` keeps errexit from killing us; an empty result then
# trips the same fallback as the no-upstream case.
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd)
wrapped_file="$script_dir/nusto-statusline.wrapped.sh"
upstream_out=""
if [ -s "$wrapped_file" ]; then
  upstream_out=$(printf '%s' "$input" | bash "$wrapped_file" 2>/dev/null) || upstream_out=""
fi
if [ -n "$upstream_out" ]; then
  printf '%s' "$upstream_out"
else
  printf "Claude · 5h %s%% | 7d %s%%" "${five_hour_pct:-?}" "${seven_day_pct:-?}"
fi
"""#
}

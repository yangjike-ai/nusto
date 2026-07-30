#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$repo_root"

summarizer="scripts/perf/summarize_usable_input_latency.sh"
test -x "$summarizer"

fixture="$(mktemp "${TMPDIR:-/tmp}/nusto-usable-input.XXXXXX")"
trap 'rm -f "$fixture"' EXIT
cat >"$fixture" <<'JSONL'
{"generation":1,"paneId":"pane-1","usableInputLatencyMS":10}
{"generation":2,"paneId":"pane-2","usableInputLatencyMS":20}
{"generation":3,"paneId":"pane-3","usableInputLatencyMS":30}
{"generation":4,"paneId":"pane-4","usableInputLatencyMS":40}
JSONL

summary="$($summarizer "$fixture")"
jq -e '
  .usableInputMS == [10, 20, 30, 40] and
  .usableInputP95MS == 40 and
  .acceptedGenerationCount == 4
' <<<"$summary" >/dev/null

grep -q '#if PERFORMANCE_HARNESS' Sources/Terminal/TerminalSurface.swift
grep -Eq 'xctrace export .*--toc' scripts/perf/nusto_surface_gate.sh
grep -q 'usableInputP95MS' scripts/perf/nusto_surface_gate.sh

trace_line="$(grep -n 'xcrun xctrace record' scripts/perf/nusto_surface_gate.sh | head -1 | cut -d: -f1)"
switch_line="$(grep -n 'for round in .*switch_rounds' scripts/perf/nusto_surface_gate.sh | head -1 | cut -d: -f1)"
(( trace_line < switch_line ))

echo "nusto surface gate self-test: pass"

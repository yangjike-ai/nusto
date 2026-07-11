#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
validator="$repo_root/scripts/perf/validate_nusto_program_evidence.sh"
fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT
commit="$(git -C "$repo_root" rev-parse HEAD)"

write_valid_fixtures() {
  cat >"$fixture_root/2026-07-11-nusto-gate-0.json" <<JSON
{"schemaVersion":1,"buildCommit":"$commit","hardware":"Mac","os":"macOS","build":"$commit Profile","warmTenRunsMB":[301.2,302.1,303.4],"approvedFootprintMB":350,"footprintDecision":"initial-target-retained","remoteOnCPUPercent":1.4,"vmmapClassifiedRuns":["a","b","c"],"graphicsOwnedMB":[100,101,102],"nonGraphicsFloorMB":[201.2,201.1,201.4],"recalibrationFormula":"none","approvedBy":"test release owner","approvedAt":"2026-07-11T10:00:00Z","decisionEvidence":"trace"}
JSON
  cat >"$fixture_root/2026-07-11-nusto-surface-gates.json" <<JSON
{"schemaVersion":1,"buildCommit":"$commit","surfaceBackend":"existing-occlusion","functional":"pass","measuredFootprintMB":320,"idleCPUPercent":1.2,"firstFrameP95MS":100,"usableInputP95MS":90,"remoteFreshnessP95MS":800,"switchSlopeMBPerRound":0.3}
JSON
  cat >"$fixture_root/2026-07-11-nusto-remote-profile.json" <<JSON
{"schemaVersion":1,"buildCommit":"$commit","freshnessP95MS":800,"meanCPUPercent":1.2,"mainThreadMaxStallMS":90}
JSON
  cat >"$fixture_root/2026-07-11-nusto-local-pipelines-profile.json" <<JSON
{"schemaVersion":1,"buildCommit":"$commit","atlas":{"semanticTests":"pass","maxMainThreadStallMS":90},"context":{"eventSequenceTests":"pass"},"quota":{"unrelatedEventLoads":0}}
JSON
  cat >"$fixture_root/2026-07-11-nusto-update-cleanup.json" <<JSON
{"schemaVersion":1,"buildCommit":"$commit","pathBoundaryTests":"pass","crashRecovery":"pass","readyPreservation":"pass","ambiguousOwnershipDeletes":0}
JSON
}

expect_rejected() {
  if NUSTO_EVIDENCE_ROOT="$fixture_root" "$validator" >/dev/null 2>&1; then
    echo "expected validator rejection: $1" >&2
    exit 1
  fi
}

write_valid_fixtures
NUSTO_EVIDENCE_ROOT="$fixture_root" "$validator" >/dev/null

jq '.warmTenRunsMB[1] = 0' "$fixture_root/2026-07-11-nusto-gate-0.json" >"$fixture_root/gate.tmp"
mv "$fixture_root/gate.tmp" "$fixture_root/2026-07-11-nusto-gate-0.json"
expect_rejected "unmeasured zero"

write_valid_fixtures
jq '.buildCommit = "0000000000000000000000000000000000000000"' "$fixture_root/2026-07-11-nusto-remote-profile.json" >"$fixture_root/remote.tmp"
mv "$fixture_root/remote.tmp" "$fixture_root/2026-07-11-nusto-remote-profile.json"
expect_rejected "stale or unknown commit"

write_valid_fixtures
jq '.surfaceBackend = "rejected"' "$fixture_root/2026-07-11-nusto-surface-gates.json" >"$fixture_root/surface.tmp"
mv "$fixture_root/surface.tmp" "$fixture_root/2026-07-11-nusto-surface-gates.json"
expect_rejected "rejected surface backend"

echo "validate_nusto_program_evidence tests passed"

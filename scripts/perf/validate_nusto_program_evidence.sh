#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
evidence_root="${NUSTO_EVIDENCE_ROOT:-$repo_root/docs/superpowers/evidence}"
gate0="$evidence_root/2026-07-11-nusto-gate-0.json"
surface="$evidence_root/2026-07-11-nusto-surface-gates.json"
remote="$evidence_root/2026-07-11-nusto-remote-profile.json"
localp="$evidence_root/2026-07-11-nusto-local-pipelines-profile.json"
update="$evidence_root/2026-07-11-nusto-update-cleanup.json"

for file in "$gate0" "$surface" "$remote" "$localp" "$update"; do
  test -f "$file"
  jq -e '.schemaVersion == 1' "$file" >/dev/null
  commit="$(jq -er '.buildCommit | select(type == "string" and length == 40)' "$file")"
  git -C "$repo_root" cat-file -e "$commit^{commit}"
  git -C "$repo_root" merge-base --is-ancestor "$commit" HEAD
done

jq -e '
  (.hardware | type == "string" and length > 0) and
  (.os | type == "string" and length > 0) and
  (.build | type == "string" and length > 0) and
  (.warmTenRunsMB | type == "array" and length == 3 and all(.[]; type == "number" and . > 0)) and
  (.approvedFootprintMB | type == "number" and . > 0) and
  (.footprintDecision == "initial-target-retained" or .footprintDecision == "written-recalibration") and
  (.remoteOnCPUPercent | type == "number" and . > 0) and
  (.vmmapClassifiedRuns | type == "array" and length == 3 and all(.[]; type == "string" and length > 0)) and
  (.graphicsOwnedMB | type == "array" and length == 3 and all(.[]; type == "number" and . > 0)) and
  (.nonGraphicsFloorMB | type == "array" and length == 3 and all(.[]; type == "number" and . > 0)) and
  (.recalibrationFormula | type == "string" and length > 0) and
  (.approvedBy | type == "string" and length > 0 and . != "release owner") and
  (.approvedAt | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T")) and
  (.decisionEvidence | type == "string" and length > 0)
' "$gate0" >/dev/null

target="$(jq -er '.approvedFootprintMB' "$gate0")"
remote_cpu="$(jq -er '.remoteOnCPUPercent' "$gate0")"

jq -e --argjson target "$target" '
  (.surfaceBackend == "existing-occlusion" or .surfaceBackend == "ghostty-fork") and
  .functional == "pass" and
  (.measuredFootprintMB | type == "number" and . > 0 and . <= $target) and
  (.idleCPUPercent | type == "number" and . > 0 and . <= 2) and
  (.firstFrameP95MS | type == "number" and . > 0 and . <= 150) and
  (.usableInputP95MS | type == "number" and . > 0 and . <= 150) and
  (.remoteFreshnessP95MS | type == "number" and . > 0 and . <= 1000) and
  (.switchSlopeMBPerRound | type == "number" and . >= 0 and . <= 1)
' "$surface" >/dev/null

jq -e --argjson cpu "$remote_cpu" '
  (.freshnessP95MS | type == "number" and . > 0 and . <= 1000) and
  (.meanCPUPercent | type == "number" and . > 0 and . <= $cpu) and
  (.mainThreadMaxStallMS | type == "number" and . > 0 and . <= 100)
' "$remote" >/dev/null

jq -e '
  .atlas.semanticTests == "pass" and
  (.atlas.maxMainThreadStallMS | type == "number" and . > 0 and . <= 100) and
  .context.eventSequenceTests == "pass" and
  .quota.unrelatedEventLoads == 0
' "$localp" >/dev/null

jq -e '
  .pathBoundaryTests == "pass" and
  .crashRecovery == "pass" and
  .readyPreservation == "pass" and
  .ambiguousOwnershipDeletes == 0
' "$update" >/dev/null

echo "Nusto program evidence validated"

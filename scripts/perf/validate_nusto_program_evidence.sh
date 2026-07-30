#!/bin/zsh
set -euo pipefail

default_repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
repo_root="${NUSTO_VALIDATE_REPO_ROOT:-$default_repo_root}"
repo_root="$(cd "$repo_root" && pwd -P)"
evidence_root="${NUSTO_EVIDENCE_ROOT:-$repo_root/docs/superpowers/evidence}"
gate0="$evidence_root/2026-07-11-nusto-gate-0.json"
surface="$evidence_root/2026-07-11-nusto-surface-gates.json"
remote="$evidence_root/2026-07-11-nusto-remote-profile.json"
localp="$evidence_root/2026-07-11-nusto-local-pipelines-profile.json"
update="$evidence_root/2026-07-11-nusto-update-cleanup.json"

require_clean_index() {
  git -C "$repo_root" diff --cached --quiet --ignore-submodules --
}

require_clean_repository() {
  require_clean_index
  git -C "$repo_root" diff --quiet --ignore-submodules --
}

require_full_validation_worktree() {
  local update_relative='' changed
  require_clean_index
  if [[ "$update" == "$repo_root"/* ]]; then
    update_relative="${update#$repo_root/}"
  fi
  while IFS= read -r changed; do
    [[ -n "$update_relative" && "$changed" == "$update_relative" ]] || return 1
  done < <(git -C "$repo_root" diff --name-only --ignore-submodules --)
}

validate_update_evidence() {
  local file="$1" commit
  test -f "$file"
  test ! -L "$file"
  commit="$(jq -er '.buildCommit | select(type == "string" and test("^[0-9a-f]{40}$"))' "$file")"
  git -C "$repo_root" cat-file -e "$commit^{commit}"
  git -C "$repo_root" merge-base --is-ancestor "$commit" HEAD
  jq -e --arg repo "$repo_root" '
    def sha: type == "string" and test("^[0-9a-f]{64}$");
    def integer: type == "number" and floor == .;
    def identity:
      (keys | sort) == ["pid","startMicroseconds","startSeconds"] and
      (.pid | integer and . > 0) and
      (.startSeconds | integer and . > 0) and
      (.startMicroseconds | integer and . >= 0 and . < 1000000);
    def role:
      (keys | sort) == ["brokerExitStatus","brokerProcessIdentity","disposition","helperExitStatus","helperProcessIdentity","observedPhase","pid","runtimeExitStatus","runtimeTimedOut","sentinelSHA256","startMicroseconds","startSeconds","targetProcessIdentity","transactionCount","transactionID"] and
      ({pid:.pid,startSeconds:.startSeconds,startMicroseconds:.startMicroseconds} | identity) and
      (.sentinelSHA256 | type == "object" and all(.[]; sha)) and
      (.targetProcessIdentity == null or (.targetProcessIdentity | identity)) and
      (.runtimeExitStatus | integer and . >= 0 and . <= 255) and
      (.runtimeTimedOut | type == "boolean");
    def transactionRole:
      role and (.transactionID | type == "string" and test("^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$")) and
      (.transactionCount | integer and . == 1);
    def noInstallProcesses:
      .helperProcessIdentity == null and .helperExitStatus == null and
      .brokerProcessIdentity == null and .brokerExitStatus == null;
    def exitedSuccessfully:
      .runtimeExitStatus == 0 and .runtimeTimedOut == false;
    def interruptedOwnerExit:
      .runtimeExitStatus != 0 and .runtimeTimedOut == false;
    def flattenedIdentity:
      {pid:.pid,startSeconds:.startSeconds,startMicroseconds:.startMicroseconds};
    def testCounts:
      (keys | sort) == ["failed","passed"] and
      (.passed | integer and . > 0) and
      (.failed | integer and . == 0);
    def roleKeys: [
      "dualInstance.contender","dualInstance.owner",
      "interruptedDownload.owner","interruptedDownload.recovery","interruptedDownload.terminator",
      "interruptedStaging.owner","interruptedStaging.recovery","interruptedStaging.terminator",
      "legacySweep.sweep","successfulInstall.install"
    ];
    def residualKeys: ["archive","candidateLock","canonicalLock","finalizationJournal","installerScript","legacyJournal","quarantine","retiredLock","staging"];
    def interruptedSentinelKeys: ["settings/sentinel.bin","updates/unowned/sentinel.bin","workspace/sentinel.bin"];
    def legacySentinelKeys: [
      "Downloads/B9913505-DCD1-47CE-A70A-D6A92D96E913",
      "Downloads/E9913505-DCD1-47CE-A70A-D6A92D96E913",
      "Downloads/F9913505-DCD1-47CE-A70A-D6A92D96E913",
      "Downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913","Downloads/nested",
      "Staging/8.9.0","Staging/install-9.10.11.zsh","Staging/install-release.zsh","Staging/release-latest"
    ];
    def topKeys: [
      "ambiguousFinalizationSkips","ambiguousOwnershipDeletes","automatedEvidence","buildCommit",
      "bundleIdentifier","crashRecovery","dualInstanceTransactions","executableSHA256","fullTestSession",
      "interruptedDownloadTermination","interruptedStagingTermination","isolationAssertions","legacySweepMatrix",
      "manualEvidence","pathBoundaryTests","quarantinePayloadPreservation","readyPreservation",
      "registrationGapResidualsExcludedFromSuccessfulInstallEvidence","schemaVersion",
      "successfulInstallResidualBytes","successfulInstallResidualPathCounts"
    ];
    . as $e |
    ((keys | sort) == (topKeys | sort)) and .schemaVersion == 1 and
    .pathBoundaryTests == "pass" and .crashRecovery == "pass" and
    .readyPreservation == "pass" and .quarantinePayloadPreservation == "pass" and
    .ambiguousFinalizationSkips == "pass" and
    .registrationGapResidualsExcludedFromSuccessfulInstallEvidence == true and
    (.ambiguousOwnershipDeletes | integer and . == 0) and
    ((.automatedEvidence | keys | sort) == (["debugBuild","focusedStartupRecoveryTests","launchMaintenanceAndPerformanceTests","programEvidenceValidatorFixtures","temporaryRootsOnly","updateShardTests"] | sort)) and
    (.automatedEvidence.focusedStartupRecoveryTests | testCounts) and
    (.automatedEvidence.updateShardTests | testCounts) and
    (.automatedEvidence.launchMaintenanceAndPerformanceTests | testCounts) and
    .automatedEvidence.debugBuild == "pass" and
    .automatedEvidence.temporaryRootsOnly == true and
    .automatedEvidence.programEvidenceValidatorFixtures == "pass" and
    ((.fullTestSession | keys | sort) == ["d5AndUpdateFailures","reason","status"]) and
    (.fullTestSession.status | type == "string" and length > 0) and
    (.fullTestSession.d5AndUpdateFailures | integer and . == 0) and
    (.fullTestSession.reason | type == "string" and length > 0) and
    .bundleIdentifier == "com.nusto.app.d5-evidence" and (.executableSHA256 | sha) and
    (.dualInstanceTransactions | integer and . == 1) and
    .interruptedDownloadTermination == "pass" and .interruptedStagingTermination == "pass" and
    .legacySweepMatrix == "pass" and
    (.successfulInstallResidualBytes | integer and . == 0) and
    ((.successfulInstallResidualPathCounts | keys | sort) == residualKeys) and
    all(.successfulInstallResidualPathCounts[]; integer and . == 0) and
    ((.isolationAssertions | keys | sort) == (["applicationsDirectoryUntouched","builtApp","bundleIdentifier","currentAndStagedAppsBelowRunRoots","executable","relaunchExecutable","root","userApplicationSupportUntouched"] | sort)) and
    .isolationAssertions.root == ($repo + "/.build/d5-evidence") and
    .isolationAssertions.bundleIdentifier == "com.nusto.app.d5-evidence" and
    (.isolationAssertions.builtApp | startswith($repo + "/.build/d5-evidence/DerivedData/") and endswith("/Nusto.app")) and
    .isolationAssertions.executable == (.isolationAssertions.builtApp + "/Contents/MacOS/Nusto") and
    .isolationAssertions.currentAndStagedAppsBelowRunRoots == true and
    .isolationAssertions.relaunchExecutable == "/usr/bin/true" and
    .isolationAssertions.applicationsDirectoryUntouched == true and
    .isolationAssertions.userApplicationSupportUntouched == true and
    ((.manualEvidence | keys | sort) == ["runnerCommand","scenarios","status","timestamp"]) and
    .manualEvidence.status == "pass" and
    .manualEvidence.runnerCommand == "scripts/perf/nusto_d5_update_evidence.sh docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json" and
    (.manualEvidence.timestamp | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
    ((.manualEvidence.scenarios | keys | sort) == roleKeys) and
    all(.manualEvidence.scenarios[]; role) and
    ($e.manualEvidence.scenarios["dualInstance.owner"] | transactionRole and noInstallProcesses and exitedSuccessfully and .targetProcessIdentity == null and .disposition == "transactionOwner" and .observedPhase == "downloading" and (.sentinelSHA256 | length) == 0) and
    ($e.manualEvidence.scenarios["dualInstance.contender"] | transactionRole and noInstallProcesses and exitedSuccessfully and .targetProcessIdentity == null and (.disposition == "busy" or .disposition == "ambiguous") and .observedPhase == "downloading" and (.sentinelSHA256 | length) == 0) and
    $e.manualEvidence.scenarios["dualInstance.owner"].transactionID == $e.manualEvidence.scenarios["dualInstance.contender"].transactionID and
    ($e.manualEvidence.scenarios["interruptedDownload.owner"] | transactionRole and noInstallProcesses and interruptedOwnerExit and .targetProcessIdentity == null and .disposition == "transactionOwner" and .observedPhase == "downloading" and ((.sentinelSHA256 | keys | sort) == interruptedSentinelKeys)) and
    ($e.manualEvidence.scenarios["interruptedDownload.terminator"] | transactionRole and noInstallProcesses and exitedSuccessfully and .targetProcessIdentity == ($e.manualEvidence.scenarios["interruptedDownload.owner"] | flattenedIdentity) and .disposition == "terminated" and .observedPhase == "downloading" and (.sentinelSHA256 | length) == 0) and
    ($e.manualEvidence.scenarios["interruptedDownload.recovery"] | transactionRole and noInstallProcesses and exitedSuccessfully and .targetProcessIdentity == ($e.manualEvidence.scenarios["interruptedDownload.owner"] | flattenedIdentity) and .disposition == "recovered" and .observedPhase == "downloading" and .sentinelSHA256 == $e.manualEvidence.scenarios["interruptedDownload.owner"].sentinelSHA256) and
    ($e.manualEvidence.scenarios["interruptedStaging.owner"] | transactionRole and noInstallProcesses and interruptedOwnerExit and .targetProcessIdentity == null and .disposition == "transactionOwner" and .observedPhase == "staging" and ((.sentinelSHA256 | keys | sort) == interruptedSentinelKeys)) and
    ($e.manualEvidence.scenarios["interruptedStaging.terminator"] | transactionRole and noInstallProcesses and exitedSuccessfully and .targetProcessIdentity == ($e.manualEvidence.scenarios["interruptedStaging.owner"] | flattenedIdentity) and .disposition == "terminated" and .observedPhase == "staging" and (.sentinelSHA256 | length) == 0) and
    ($e.manualEvidence.scenarios["interruptedStaging.recovery"] | transactionRole and noInstallProcesses and exitedSuccessfully and .targetProcessIdentity == ($e.manualEvidence.scenarios["interruptedStaging.owner"] | flattenedIdentity) and .disposition == "recovered" and .observedPhase == "staging" and .sentinelSHA256 == $e.manualEvidence.scenarios["interruptedStaging.owner"].sentinelSHA256) and
    ($e.manualEvidence.scenarios["legacySweep.sweep"] | role and noInstallProcesses and exitedSuccessfully and .targetProcessIdentity == null and .transactionID == null and .transactionCount == null and .disposition == "swept" and .observedPhase == null and ((.sentinelSHA256 | keys | sort) == legacySentinelKeys)) and
    ($e.manualEvidence.scenarios["successfulInstall.install"] | transactionRole and exitedSuccessfully and (.targetProcessIdentity | identity) and .disposition == "installed" and .observedPhase == "installing" and (.sentinelSHA256 | length) == 0 and (.helperProcessIdentity | identity) and .helperExitStatus == 0 and (.brokerProcessIdentity | identity) and .brokerExitStatus == 0 and .brokerProcessIdentity != .helperProcessIdentity)
  ' "$file" >/dev/null
}

if [[ -n "${NUSTO_VALIDATE_UPDATE_EVIDENCE_ONLY:-}" ]]; then
  require_clean_repository
  validate_update_evidence "$NUSTO_VALIDATE_UPDATE_EVIDENCE_ONLY"
  echo "Nusto update evidence validated"
  exit 0
fi

require_full_validation_worktree

for file in "$gate0" "$surface" "$remote" "$localp"; do
  test -f "$file"
  test ! -L "$file"
  jq -e '.schemaVersion == 1' "$file" >/dev/null
  commit="$(jq -er '.buildCommit | select(type == "string" and test("^[0-9a-f]{40}$"))' "$file")"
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

validate_update_evidence "$update"

echo "Nusto program evidence validated"

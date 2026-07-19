#!/bin/zsh
set -euo pipefail

source_repo="$(cd "$(dirname "$0")/../../.." && pwd)"
validator="$source_repo/scripts/perf/validate_nusto_program_evidence.sh"
fixture_parent="$(mktemp -d)"
fixture_parent="$(cd "$fixture_parent" && pwd -P)"
fixture_repo="$fixture_parent/repo"
fixture_root="$fixture_repo/docs/superpowers/evidence"
trap 'rm -rf "$fixture_parent"' EXIT
mkdir -p "$fixture_root"
git -C "$fixture_repo" init -q
git -C "$fixture_repo" config user.email validator-fixture@nusto.invalid
git -C "$fixture_repo" config user.name "Validator Fixture"
print fixture >"$fixture_repo/tracked.txt"
git -C "$fixture_repo" add tracked.txt
git -C "$fixture_repo" commit -qm base
commit="$(git -C "$fixture_repo" rev-parse HEAD)"
fixture_revision=0

write_valid_fixtures() {
  rm -f \
    "$fixture_root/2026-07-11-nusto-gate-0.json" \
    "$fixture_root/2026-07-11-nusto-surface-gates.json" \
    "$fixture_root/2026-07-11-nusto-remote-profile.json" \
    "$fixture_root/2026-07-11-nusto-local-pipelines-profile.json" \
    "$fixture_root/2026-07-11-nusto-update-cleanup.json" \
    "$fixture_root/leaf-symlink-target.json"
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
  jq -n --arg commit "$commit" --arg repo "$fixture_repo" '
    def role($pid; $transactionID; $count; $disposition; $sentinels): {
      pid:$pid,startSeconds:1700000000,startMicroseconds:$pid,
      transactionID:$transactionID,transactionCount:$count,disposition:$disposition,
      observedPhase:(if $disposition == "installed" then "installing" elif $disposition == "swept" then null else "downloading" end),
      sentinelSHA256:$sentinels,targetProcessIdentity:null,
      helperProcessIdentity:null,helperExitStatus:null,
      brokerProcessIdentity:null,brokerExitStatus:null,
      runtimeExitStatus:0,runtimeTimedOut:false
    };
    def sentinels: {
      "workspace/sentinel.bin":("a"*64),"settings/sentinel.bin":("b"*64),
      "updates/unowned/sentinel.bin":("c"*64)
    };
    {
      schemaVersion:1,buildCommit:$commit,pathBoundaryTests:"pass",crashRecovery:"pass",
      readyPreservation:"pass",quarantinePayloadPreservation:"pass",
      ambiguousFinalizationSkips:"pass",ambiguousOwnershipDeletes:0,
      registrationGapResidualsExcludedFromSuccessfulInstallEvidence:true,
      automatedEvidence:{
        focusedStartupRecoveryTests:{passed:146,failed:0},
        updateShardTests:{passed:339,failed:0},
        launchMaintenanceAndPerformanceTests:{passed:8,failed:0},
        debugBuild:"pass",temporaryRootsOnly:true,programEvidenceValidatorFixtures:"pass"
      },
      fullTestSession:{status:"test-host-restarted",d5AndUpdateFailures:0,
        reason:"The test host restarted after the D5 and Update tests completed."},
      bundleIdentifier:"com.nusto.app.d5-evidence",executableSHA256:("a"*64),
      dualInstanceTransactions:1,interruptedDownloadTermination:"pass",
      interruptedStagingTermination:"pass",legacySweepMatrix:"pass",
      successfulInstallResidualBytes:0,
      successfulInstallResidualPathCounts:{archive:0,candidateLock:0,canonicalLock:0,
        finalizationJournal:0,installerScript:0,legacyJournal:0,quarantine:0,retiredLock:0,staging:0},
      isolationAssertions:{root:($repo+"/.build/d5-evidence"),bundleIdentifier:"com.nusto.app.d5-evidence",
        builtApp:($repo+"/.build/d5-evidence/DerivedData/Build/Products/Debug/Nusto.app"),
        executable:($repo+"/.build/d5-evidence/DerivedData/Build/Products/Debug/Nusto.app/Contents/MacOS/Nusto"),
        currentAndStagedAppsBelowRunRoots:true,relaunchExecutable:"/usr/bin/true",
        applicationsDirectoryUntouched:true,userApplicationSupportUntouched:true},
      manualEvidence:{status:"pass",
        runnerCommand:"scripts/perf/nusto_d5_update_evidence.sh docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json",
        timestamp:"2026-07-19T10:00:00Z",
        scenarios:{
          "dualInstance.owner":role(101;"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA";1;"transactionOwner";{}),
          "dualInstance.contender":role(102;"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA";1;"busy";{}),
          "interruptedDownload.owner":(role(201;"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB";1;"transactionOwner";sentinels)+{runtimeExitStatus:137}),
          "interruptedDownload.terminator":(role(202;"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB";1;"terminated";{})+{targetProcessIdentity:{pid:201,startSeconds:1700000000,startMicroseconds:201}}),
          "interruptedDownload.recovery":(role(203;"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB";1;"recovered";sentinels)+{targetProcessIdentity:{pid:201,startSeconds:1700000000,startMicroseconds:201}}),
          "interruptedStaging.owner":(role(301;"CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC";1;"transactionOwner";sentinels)+{observedPhase:"staging",runtimeExitStatus:137}),
          "interruptedStaging.terminator":(role(302;"CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC";1;"terminated";{})+{observedPhase:"staging",targetProcessIdentity:{pid:301,startSeconds:1700000000,startMicroseconds:301}}),
          "interruptedStaging.recovery":(role(303;"CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC";1;"recovered";sentinels)+{observedPhase:"staging",targetProcessIdentity:{pid:301,startSeconds:1700000000,startMicroseconds:301}}),
          "legacySweep.sweep":role(401;null;null;"swept";(
            ["Downloads/B9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/E9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/F9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913","Downloads/nested","Staging/8.9.0","Staging/install-9.10.11.zsh","Staging/install-release.zsh","Staging/release-latest"] |
            map({key:.,value:("d"*64)}) | from_entries)),
          "successfulInstall.install":(role(501;"DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD";1;"installed";{})+
            {targetProcessIdentity:{pid:987653,startSeconds:1700000001,startMicroseconds:2},
             helperProcessIdentity:{pid:601,startSeconds:1700000001,startMicroseconds:1},helperExitStatus:0,
             brokerProcessIdentity:{pid:602,startSeconds:1700000001,startMicroseconds:2},brokerExitStatus:0})
        }}
    }
  ' >"$fixture_root/2026-07-11-nusto-update-cleanup.json"
}

commit_fixtures() {
  fixture_revision=$(( fixture_revision + 1 ))
  git -C "$fixture_repo" add -A
  git -C "$fixture_repo" commit --allow-empty -qm "fixture $fixture_revision"
}

run_validator() {
  NUSTO_VALIDATE_REPO_ROOT="$fixture_repo" NUSTO_EVIDENCE_ROOT="$fixture_root" \
    "$validator" >/dev/null 2>&1
}

expect_rejected() {
  commit_fixtures
  if run_validator; then
    echo "expected validator rejection: $1" >&2
    exit 1
  fi
}

expect_repository_state_rejected() {
  if run_validator; then
    echo "expected repository-state rejection: $1" >&2
    exit 1
  fi
}

run_update_only_validator() {
  NUSTO_VALIDATE_REPO_ROOT="$fixture_repo" \
    NUSTO_VALIDATE_UPDATE_EVIDENCE_ONLY="$fixture_root/2026-07-11-nusto-update-cleanup.json" \
    "$validator" >/dev/null 2>&1
}

write_valid_fixtures
commit_fixtures
run_validator

jq '.manualEvidence.timestamp = "2026-07-19T10:00:01Z"' \
  "$fixture_root/2026-07-11-nusto-update-cleanup.json" >"$fixture_root/update.tmp"
mv "$fixture_root/update.tmp" "$fixture_root/2026-07-11-nusto-update-cleanup.json"
run_validator
commit_fixtures

print unrelated-dirty >>"$fixture_repo/tracked.txt"
expect_repository_state_rejected "unrelated unstaged tracked change"

write_valid_fixtures
commit_fixtures
print staged-dirty >>"$fixture_repo/tracked.txt"
git -C "$fixture_repo" add tracked.txt
expect_repository_state_rejected "dirty index"

write_valid_fixtures
commit_fixtures
run_update_only_validator
print update-only-dirty >>"$fixture_repo/tracked.txt"
if run_update_only_validator; then
  echo "expected update-only clean-repository rejection" >&2
  exit 1
fi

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

for mutation in \
  '.buildCommit = "not-a-commit"' \
  '.bundleIdentifier = "com.nusto.app"' \
  '.executableSHA256 = "ABC"' \
  '.dualInstanceTransactions = 2' \
  '.interruptedDownloadTermination = "pending"' \
  '.interruptedStagingTermination = "pending"' \
  '.legacySweepMatrix = "pending"' \
  '.quarantinePayloadPreservation = "pending"' \
  '.ambiguousFinalizationSkips = "pending"' \
  '.registrationGapResidualsExcludedFromSuccessfulInstallEvidence = false' \
  '.ambiguousOwnershipDeletes = 1' \
  '.successfulInstallResidualBytes = 1' \
  '.manualEvidence.extra = true' \
  'del(.manualEvidence.status)' \
  '.manualEvidence.status = "pending"' \
  '.manualEvidence.runnerCommand = ""' \
  '.manualEvidence.timestamp = "not-a-time"' \
  'del(.manualEvidence.scenarios["dualInstance.owner"])' \
  '.manualEvidence.scenarios.extra = .manualEvidence.scenarios["dualInstance.owner"]' \
  '.manualEvidence.scenarios["dualInstance.owner"].startSeconds = 0' \
  '.manualEvidence.scenarios["dualInstance.owner"].pid = 101.5' \
  '.manualEvidence.scenarios["dualInstance.owner"].startSeconds = 1700000000.5' \
  '.manualEvidence.scenarios["dualInstance.owner"].startMicroseconds = 101.5' \
  '.manualEvidence.scenarios["dualInstance.owner"].transactionCount = 1.5' \
  '.manualEvidence.scenarios["dualInstance.owner"].extra = true' \
  'del(.manualEvidence.scenarios["dualInstance.owner"].targetProcessIdentity)' \
  '.manualEvidence.scenarios["dualInstance.owner"].targetProcessIdentity = {pid:999,startSeconds:1700000000,startMicroseconds:999}' \
  '.manualEvidence.scenarios["interruptedDownload.terminator"].targetProcessIdentity.startMicroseconds = 999' \
  '.manualEvidence.scenarios["interruptedStaging.recovery"].targetProcessIdentity = null' \
  '.manualEvidence.scenarios["successfulInstall.install"].targetProcessIdentity = null' \
  '.manualEvidence.scenarios["dualInstance.owner"].runtimeTimedOut = true' \
  '.manualEvidence.scenarios["dualInstance.owner"].runtimeExitStatus = "0"' \
  '.manualEvidence.scenarios["interruptedDownload.owner"].runtimeExitStatus = 0' \
  '.manualEvidence.scenarios["interruptedDownload.recovery"].runtimeExitStatus = 7' \
  '.manualEvidence.scenarios["interruptedDownload.owner"].sentinelSHA256 = {}' \
  'del(.manualEvidence.scenarios["successfulInstall.install"].brokerProcessIdentity)' \
  '.manualEvidence.scenarios["successfulInstall.install"].brokerExitStatus = 9' \
  '.manualEvidence.scenarios["successfulInstall.install"].brokerProcessIdentity = .manualEvidence.scenarios["successfulInstall.install"].helperProcessIdentity' \
  '.manualEvidence.scenarios["dualInstance.owner"].brokerProcessIdentity = {pid:603,startSeconds:1700000001,startMicroseconds:3} | .manualEvidence.scenarios["dualInstance.owner"].brokerExitStatus = 0' \
  '.successfulInstallResidualPathCounts.archive = 1' \
  '.isolationAssertions.currentAndStagedAppsBelowRunRoots = false' \
  '.isolationAssertions.relaunchExecutable = "/bin/false"' \
  '.automatedEvidence.extra = true' \
  'del(.automatedEvidence.focusedStartupRecoveryTests)' \
  '.automatedEvidence.focusedStartupRecoveryTests.extra = true' \
  '.automatedEvidence.focusedStartupRecoveryTests.passed = 0' \
  '.automatedEvidence.focusedStartupRecoveryTests.passed = "146"' \
  '.automatedEvidence.focusedStartupRecoveryTests.passed = 146.5' \
  '.automatedEvidence.focusedStartupRecoveryTests.failed = 0.5' \
  '.automatedEvidence.updateShardTests.failed = 1' \
  '.automatedEvidence.launchMaintenanceAndPerformanceTests.failed = false' \
  '.automatedEvidence.debugBuild = "pending"' \
  '.automatedEvidence.temporaryRootsOnly = false' \
  '.automatedEvidence.programEvidenceValidatorFixtures = "pending"' \
  '.fullTestSession.extra = true' \
  'del(.fullTestSession.status)' \
  '.fullTestSession.status = ""' \
  '.fullTestSession.reason = null' \
  '.fullTestSession.d5AndUpdateFailures = 1' \
  '.fullTestSession.d5AndUpdateFailures = "0"' \
  '.fullTestSession.d5AndUpdateFailures = 0.5' \
  '.ambiguousOwnershipDeletes = 0.5' \
  '.dualInstanceTransactions = 1.5' \
  '.successfulInstallResidualBytes = 0.5' \
  '.successfulInstallResidualPathCounts.archive = 0.5' \
  '.unexpectedTopLevel = true' \
  'del(.quarantinePayloadPreservation)'
do
  write_valid_fixtures
  jq "$mutation" "$fixture_root/2026-07-11-nusto-update-cleanup.json" >"$fixture_root/update.tmp"
  mv "$fixture_root/update.tmp" "$fixture_root/2026-07-11-nusto-update-cleanup.json"
  expect_rejected "$mutation"
done

for leaf in \
  2026-07-11-nusto-gate-0.json \
  2026-07-11-nusto-surface-gates.json \
  2026-07-11-nusto-remote-profile.json \
  2026-07-11-nusto-local-pipelines-profile.json
do
  write_valid_fixtures
  cp "$fixture_root/$leaf" "$fixture_root/leaf-symlink-target.json"
  rm "$fixture_root/$leaf"
  ln -s leaf-symlink-target.json "$fixture_root/$leaf"
  expect_rejected "symlinked leaf evidence: $leaf"
done

echo "validate_nusto_program_evidence tests passed"

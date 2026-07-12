#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo_root"

evidence_path="${1:-docs/superpowers/evidence/2026-07-11-nusto-local-pipelines-profile.json}"
artifact_dir=".build/perf/local-pipelines"
derived_data=".build/c6-profile"
commit="$(git rev-parse HEAD)"

if [[ -n "$(git status --short --untracked-files=no)" ]]; then
  print -u2 "tracked worktree must be clean before profiling buildCommit=$commit"
  exit 1
fi

rm -rf "$artifact_dir" "$derived_data"
mkdir -p "$artifact_dir"

xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug \
  -destination 'platform=macOS' -testLanguage en \
  -only-testing:nustoTests/PerformanceFixtureTests \
  -only-testing:nustoTests/AtlasWatchFilterTests \
  -only-testing:nustoTests/AtlasRefreshCoordinatorTests \
  -only-testing:nustoTests/AtlasSnapshotBuilderTests \
  -only-testing:nustoTests/TranscriptTailReaderTests \
  -only-testing:nustoTests/ContextStaleSchedulerTests \
  -only-testing:nustoTests/QuotaPollerTests \
  -only-testing:nustoTests/CodexUsageReaderTests test \
  >"$artifact_dir/semantic-tests.log" 2>&1

xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Profile \
  -destination 'platform=macOS' -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=NO \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PERFORMANCE_HARNESS' build \
  >"$artifact_dir/profile-build.log" 2>&1

app="$derived_data/Build/Products/Profile/Nusto.app"
[[ -x "$app/Contents/MacOS/Nusto" ]] || {
  print -u2 "missing Profile executable: $app/Contents/MacOS/Nusto"
  exit 1
}
app_executable="$app/Contents/MacOS/Nusto"
app_sha="$(shasum -a 256 "$app_executable" | awk '{print $1}')"

trace_entries='[]'
for scenario in atlas context quota; do
  root="$(mktemp -d "/tmp/nusto-c6-${scenario}.XXXXXX")"
  result="$artifact_dir/${scenario}.json"
  trace="$artifact_dir/${scenario}.trace"
  toc="$artifact_dir/${scenario}-toc.xml"
  stdout="$artifact_dir/${scenario}-stdout.log"
  rm -rf "$trace"
  xcrun xctrace record --quiet --no-prompt --template 'Time Profiler' \
    --time-limit 180s --output "$trace" --target-stdout "$stdout" \
    --env "NUSTO_PERF_FIXTURE=local-pipelines" \
    --env "NUSTO_PERF_ROOT=$root" \
    --env "NUSTO_LOCAL_PIPELINE_SCENARIO=$scenario" \
    --env "NUSTO_LOCAL_PIPELINE_OUTPUT=$repo_root/$result" \
    --env "NUSTO_BUILD_COMMIT=$commit" \
    --launch -- /usr/bin/env "$repo_root/$app_executable"
  rm -rf "$root"

  [[ -s "$result" ]] || { print -u2 "missing $scenario result"; exit 1; }
  jq -e --arg commit "$commit" \
    '.buildCommit == $commit and .scenario != null and (.error | not)' \
    "$result" >/dev/null
  xcrun xctrace export --input "$trace" --toc --output "$toc"
  [[ -s "$toc" ]] || { print -u2 "empty xctrace TOC for $scenario"; exit 1; }
  grep -q '<end-reason>Target app exited</end-reason>' "$toc"
  grep -q 'schema="time-profile"' "$toc"
  grep -q "NUSTO_BUILD_COMMIT.*value=\"$commit\"" "$toc"
  sha="$(shasum -a 256 "$toc" | awk '{print $1}')"
  trace_entries="$(jq -c \
    --arg scenario "$scenario" \
    --arg trace "$trace" \
    --arg toc "$toc" \
    --arg sha "$sha" \
    --arg executable "$app_executable" \
    --arg executableSHA "$app_sha" \
    '. + [{scenario:$scenario, trace:$trace, toc:$toc, tocSHA256:$sha,
      executable:$executable, executableSHA256:$executableSHA}]' \
    <<<"$trace_entries")"
done

atlas="$artifact_dir/atlas.json"
context="$artifact_dir/context.json"
quota="$artifact_dir/quota.json"

jq -e '
  .measurement.nodeCount == 300 and
  .measurement.burstBuildCount == 2 and
  (.measurement.stallSampleCount > 0) and
  .measurement.stallExpectedIntervalMS == 10 and
  (.measurement.maxMainThreadStallMS > 0) and
  (.measurement.maxMainThreadStallMS <= 100)
' "$atlas" >/dev/null
jq -e '
  (.measurement.toolResultBytes >= 1000000) and
  (.measurement.toolResultTokens > 0) and
  (.measurement.stallSampleCount > 0) and
  .measurement.stallExpectedIntervalMS == 10 and
  .measurement.perPaneIdleTicks == 0 and
  (.measurement.maxMainThreadStallMS > 0)
' "$context" >/dev/null
jq -e '
  .measurement.unrelatedEventLoads == 0 and
  (.measurement.fallbackSeconds >= 55) and
  (.measurement.fallbackSeconds <= 65) and
  .measurement.duplicatePublications == 0 and
  (.measurement.idleSeconds >= 120) and
  (.measurement.churnEvents > 0)
' "$quota" >/dev/null

mkdir -p "$(dirname "$evidence_path")"
jq -n \
  --arg commit "$commit" \
  --arg measuredAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --slurpfile atlas "$atlas" \
  --slurpfile context "$context" \
  --slurpfile quota "$quota" \
  --argjson traces "$trace_entries" \
  '{
    schemaVersion: 1,
    buildCommit: $commit,
    measuredAt: $measuredAt,
    atlas: {
      semanticTests: "pass",
      maxMainThreadStallMS: $atlas[0].measurement.maxMainThreadStallMS,
      burstBuildCount: $atlas[0].measurement.burstBuildCount
    },
    context: {
      eventSequenceTests: "pass",
      perPaneIdleTicks: $context[0].measurement.perPaneIdleTicks,
      maxMainThreadStallMS: $context[0].measurement.maxMainThreadStallMS
    },
    quota: {
      unrelatedEventLoads: $quota[0].measurement.unrelatedEventLoads,
      fallbackSeconds: $quota[0].measurement.fallbackSeconds,
      duplicatePublications: $quota[0].measurement.duplicatePublications
    },
    traces: $traces
  }' >"$evidence_path"

jq -e --arg commit "$commit" '
  .schemaVersion == 1 and
  .buildCommit == $commit and
  .atlas.semanticTests == "pass" and
  (.atlas.maxMainThreadStallMS > 0 and .atlas.maxMainThreadStallMS <= 100) and
  .atlas.burstBuildCount == 2 and
  .context.eventSequenceTests == "pass" and
  .context.perPaneIdleTicks == 0 and
  (.context.maxMainThreadStallMS > 0) and
  .quota.unrelatedEventLoads == 0 and
  (.quota.fallbackSeconds >= 55 and .quota.fallbackSeconds <= 65) and
  .quota.duplicatePublications == 0 and
  (.traces | length) == 3
' "$evidence_path" >/dev/null

print "local pipeline evidence: $evidence_path"

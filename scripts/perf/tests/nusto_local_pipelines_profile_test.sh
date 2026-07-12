#!/bin/zsh
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$repo_root"

script="scripts/perf/nusto_local_pipelines_profile.sh"
grep -q "NUSTO_PERF_FIXTURE=local-pipelines" "$script"
grep -q "for scenario in atlas context quota" "$script"
grep -q -- "--time-limit 180s" "$script"
grep -q "idleSeconds >= 120" "$script"
grep -q "burstBuildCount == 2" "$script"
grep -q "unrelatedEventLoads == 0" "$script"
grep -q "tracked worktree must be clean" "$script"
grep -q '/usr/bin/env.*app_executable' "$script"
grep -q 'Target app exited' "$script"
grep -q 'executableSHA256' "$script"

if grep -q 'maxMainThreadStallMS: 0' "$script"; then
  print -u2 "profile script must not write placeholder stall values"
  exit 1
fi

print "nusto_local_pipelines_profile_test: pass"

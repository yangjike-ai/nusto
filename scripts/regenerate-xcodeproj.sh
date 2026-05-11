#!/usr/bin/env bash
# Wraps `xcodegen generate` and patches in knownRegions for languages
# xcodegen doesn't auto-detect from `.xcstrings`. Run this instead of
# `xcodegen generate` directly when you change project.yml.
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate

# Inject zh-Hans into knownRegions if missing. xcodegen 2.45 doesn't
# have a top-level knownRegions field and won't pick up languages from
# Localizable.xcstrings content — so the AppleLanguages override has
# no zh-Hans bundle to fall back on without this patch.
PBXPROJ="nusto.xcodeproj/project.pbxproj"
if ! grep -q "zh-Hans," "$PBXPROJ"; then
  /usr/bin/sed -i '' '
    /knownRegions = (/{
      :loop
      N
      /);/!b loop
      s|knownRegions = (\([^)]*\));|knownRegions = (\1\t\t\t\t"zh-Hans",\n\t\t\t);|
    }
  ' "$PBXPROJ"
  echo "✓ Patched knownRegions to include zh-Hans"
fi

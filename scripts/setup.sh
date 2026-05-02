#!/usr/bin/env bash
# nusto - AGPL-3.0+
set -euo pipefail

# Initialize submodules + build GhosttyKit.xcframework

cd "$(dirname "$0")/.."

echo "[nusto] init submodules"
git submodule update --init --recursive

echo "[nusto] build GhosttyKit (universal, ReleaseFast)"
cd ghostty
zig build -Demit-xcframework=true \
          -Dxcframework-target=universal \
          -Doptimize=ReleaseFast

echo "[nusto] copy xcframework to repo root"
cd ..
rm -rf GhosttyKit.xcframework
cp -R ghostty/macos/GhosttyKit.xcframework ./

echo "[nusto] setup complete"

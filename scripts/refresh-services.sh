#!/usr/bin/env bash
# refresh-services.sh — make Finder pick up Nusto's NSServices changes
# in development. Production installs get registered automatically by
# Launch Services; in dev, macOS caches service definitions per-app and
# only re-reads after pbs is nudged.
#
# Usage:
#   ./Scripts/refresh-services.sh
#
# After running: right-click a folder in Finder; the new entries should
# appear under Services. If they don't, log out + back in (the most
# reliable cache flush).

set -euo pipefail

/System/Library/CoreServices/pbs -update
killall pbs 2>/dev/null || true
echo "Services refreshed. Right-click a folder in Finder to verify."

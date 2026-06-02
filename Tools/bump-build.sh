#!/usr/bin/env bash
# bump-build.sh — increment CFBundleVersion (build number) across all targets.
#
# Run before archiving for TestFlight:
#   ./Tools/bump-build.sh
#
# Mise and ShareExtension share the build number, which is what TestFlight expects.

set -euo pipefail

cd "$(dirname "$0")/.."

current=$(xcrun agvtool what-version -terse)
xcrun agvtool next-version -all >/dev/null
new=$(xcrun agvtool what-version -terse)

echo "Build number: $current → $new"

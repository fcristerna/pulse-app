#!/bin/bash
set -eu
tests=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$tests/../../.." && pwd)
sources=${1:-"$repo/modules/WorkoutLog/Sources"}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# DEBUG compiles the synthetic Health reader, which release builds never contain.
xcrun swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -D DEBUG -module-cache-path "$scratch/module-cache" "$sources"/*.swift "$tests/../Sources/PersonalJournal.swift" "$tests/../Sources/PersonalPlanning.swift" "$tests/HealthSyncScenario.swift" -o "$scratch/health-sync-scenario"
"$scratch/health-sync-scenario"

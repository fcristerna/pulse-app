#!/bin/bash
set -eu
tests=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$tests/../../.." && pwd)
sources=${1:-"$repo/modules/WorkoutLog/Sources"}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -module-cache-path "$scratch/module-cache" "$sources"/*.swift "$tests/../Sources/PersonalJournal.swift" "$tests/../Sources/PersonalPlanning.swift" "$tests/../Sources/HealthMetricCatalog.swift" "$tests/../Sources/HealthMetricStore.swift" "$tests/../Sources/HealthMetricSync.swift" "$tests/PersonalPlanningScenario.swift" -o "$scratch/planning-scenario"
"$scratch/planning-scenario"

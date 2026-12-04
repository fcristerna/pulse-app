#!/bin/bash
set -eu
tests=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$tests/../../.." && pwd)
sources=${1:-"$repo/modules/WorkoutLog/Sources"}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# DEBUG compiles the synthetic Health reader, which release builds never contain.
# The HealthKit adapter compiles against the macOS SDK; Health data itself is unavailable on a Mac.
xcrun swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -D DEBUG -module-cache-path "$scratch/module-cache" "$sources"/*.swift "$tests/../Sources/PersonalJournal.swift" "$tests/../Sources/PersonalPlanning.swift" "$tests/../Sources/PersonalHealthReview.swift" "$tests/../Sources/HealthRecordMapping.swift" "$tests/../Sources/HealthKitChangeSource.swift" "$tests/../Sources/SigningInfo.swift" "$tests/../Sources/PersonalTrends.swift" "$tests/../Sources/HealthMetricCatalog.swift" "$tests/../Sources/HealthMetricStore.swift" "$tests/../Sources/HealthMetricSync.swift" "$tests/../Sources/MetricTrends.swift" "$tests/../Sources/SyntheticMetrics.swift" "$tests/../Sources/HealthKitMetricSource.swift" "$tests/../Sources/MetricBoard.swift" "$tests/../Sources/ReplicaExport.swift" "$tests/../Sources/PersonalDemoSeed.swift" "$tests/HealthSyncScenario.swift" "$tests/HealthReviewChecks.swift" "$tests/TrendsChecks.swift" "$tests/CombinedWorkoutChecks.swift" "$tests/MetricChecks.swift" "$tests/ReplicaChecks.swift" -o "$scratch/health-sync-scenario"
"$scratch/health-sync-scenario"

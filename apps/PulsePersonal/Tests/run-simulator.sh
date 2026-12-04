#!/bin/bash
# Reproduce the two-app journey using an already installed iOS simulator runtime.
set -euo pipefail
if [[ $# != 1 || $1 != /* || -e $1 ]]; then
    echo "Usage: bash run-simulator.sh /absolute/path/to/new-evidence-folder" >&2
    exit 2
fi
result=$1
mkdir -m 700 "$result"
repo=$(cd "$(dirname "$0")/../../.." && pwd)
scratch=$(mktemp -d)
device=""
cleanup() {
    if [[ -n $device ]]; then
        xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
        xcrun simctl delete "$device" || echo "Could not remove the test simulator $device" >&2
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
device=$(xcrun simctl create PulsePersonal-QA "${PULSE_TEST_DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-17}" "${PULSE_TEST_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-26-5}")
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
common=(-destination "id=$device" -disableAutomaticPackageResolution -skipPackageUpdates CODE_SIGNING_ALLOWED=NO)
xcodebuild -project "$repo/apps/PulseDemo/PulseDemo.xcodeproj" -scheme PulseDemo -configuration Debug -derivedDataPath "$scratch/demo" "${common[@]}" build > "$result/demo-build.log" 2>&1
xcrun simctl install "$device" "$scratch/demo/Build/Products/Debug-iphonesimulator/PulseDemo.app"
personal=(-project "$repo/apps/PulsePersonal/PulsePersonal.xcodeproj" -scheme PulsePersonal -configuration Debug -derivedDataPath "$scratch/personal" -parallel-testing-enabled NO)
xcodebuild "${personal[@]}" "${common[@]}" build-for-testing > "$result/personal-build.log" 2>&1

run_suite() {
    local suite=$1 name=$2 summary=$3 captures=$4
    local bundle="$scratch/$name.xcresult"
    xcodebuild "${personal[@]}" "${common[@]}" -only-testing:"PulsePersonalUITests/$suite" -resultBundlePath "$bundle" test-without-building > "$result/$name-test.log" 2>&1
    xcrun xcresulttool get test-results summary --path "$bundle" > "$result/$summary"
    xcrun xcresulttool export attachments --path "$bundle" --output-path "$result/$captures"
}
run_suite PersonalJourneyUITests personal test-summary.json attachments
# The two independent journeys each start with the empty container of this disposable device.
xcrun simctl uninstall "$device" org.pulseproject.personal
run_suite PersonalPlanningUITests planning planning-test-summary.json planning-attachments
xcrun simctl uninstall "$device" org.pulseproject.personal
run_suite PersonalHealthUITests health health-test-summary.json health-attachments
xcrun simctl uninstall "$device" org.pulseproject.personal
run_suite PersonalTrendsUITests trends trends-test-summary.json trends-attachments
xcrun simctl uninstall "$device" org.pulseproject.personal
run_suite PersonalCombineUITests combine combine-test-summary.json combine-attachments
xcrun simctl uninstall "$device" org.pulseproject.personal
run_suite PersonalAccessibilityUITests accessibility accessibility-test-summary.json accessibility-attachments
xcrun simctl uninstall "$device" org.pulseproject.personal
run_suite PersonalReplicaUITests/testCopyToMyMacTurnsOnShowsReadyAndTurnsOff replica replica-test-summary.json replica-attachments

# The test leaves Copy to my Mac on. The Mac job takes that copy as it would from the iPhone,
# then Pulse for Mac opens it and captures every section in light and dark, stopped after 3 minutes at most.
home="$scratch/replica"
job=(python3 -I "$repo/apps/PulsePersonal/Replica/replica.py" --home "$home" --simulator "$device")
{ "${job[@]}" setup && "${job[@]}" run && "${job[@]}" run; } > "$result/replica-job.log" 2>&1
grep -q "This Mac has a new copy from the iPhone." "$result/replica-job.log"
grep -q "The copy on this Mac is up to date." "$result/replica-job.log"
xcodebuild -project "$repo/apps/PulsePersonal/PulsePersonal.xcodeproj" -scheme PulseMac -configuration Debug \
    -derivedDataPath "$scratch/mac" -destination platform=macOS build > "$result/mac-build.log" 2>&1
mac=0
PULSE_REPLICA_HOME="$home" PULSE_MAC_SNAPSHOT="$result/mac-captures" PULSE_PERSONAL_NOW=2026-12-09T03:00:00Z \
    PULSE_MAC_METRIC=heart.resting perl -e 'alarm shift; exec @ARGV' 180 "$scratch/mac/Build/Products/Debug/Pulse.app/Contents/MacOS/Pulse" \
    > "$result/mac-captures.log" 2>&1 || mac=$?
if [[ $mac == 3 ]]; then
    echo "Pulse for Mac captures skipped: the screen was locked or asleep. Everything else passed." >&2
elif [[ $mac != 0 ]]; then
    cat "$result/mac-captures.log" >&2
    exit 1
fi

# Turned off on the phone, even mid-snapshot, the copy leaves the Mac at the next check.
run_suite PersonalReplicaUITests/testTurningItOffAtOnceStaysOff replica-off replica-off-test-summary.json replica-off-attachments
"${job[@]}" run > "$result/replica-off-job.log" 2>&1
grep -q "Copy to my Mac is off on the iPhone, so the copy on this Mac was removed." "$result/replica-off-job.log"
if [[ -e $home/data.noindex/current.json ]] || ls -d "$home"/data.noindex/gen-* > /dev/null 2>&1; then
    echo "The copy stayed on the Mac after Copy to my Mac was turned off." >&2
    exit 1
fi

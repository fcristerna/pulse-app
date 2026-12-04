"""Verify an unsigned Pulse Personal device build using only installed tools and assets."""

import argparse
import hashlib
import json
import plistlib
import subprocess
import tempfile
from pathlib import Path


POLICY = '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
NAME = "PulsePersonal"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def output(*command):
    return subprocess.check_output(command, text=True).strip()


def verify(root, scratch):
    project = root / "apps" / NAME / (NAME + ".xcodeproj")
    derived = scratch / "DerivedData"
    log = scratch / "build.log"
    with log.open("w") as stream:
        result = subprocess.run(
            [
                "/usr/bin/sandbox-exec",
                "-p",
                POLICY,
                "/usr/bin/xcodebuild",
                "-project",
                str(project),
                "-scheme",
                NAME,
                "-configuration",
                "Release",
                "-destination",
                "generic/platform=iOS",
                "-sdk",
                "iphoneos",
                "-derivedDataPath",
                str(derived),
                "-disableAutomaticPackageResolution",
                "-skipPackageUpdates",
                "-jobs",
                "1",
                "ARCHS=arm64",
                "CODE_SIGNING_ALLOWED=NO",
                "CODE_SIGNING_REQUIRED=NO",
                "COMPILER_INDEX_STORE_ENABLE=NO",
                "build",
            ],
            stdout=stream,
            stderr=subprocess.STDOUT,
        )
    require(result.returncode == 0, log.read_text(errors="replace")[-4500:])
    app = derived / "Build/Products/Release-iphoneos" / (NAME + ".app")
    executable = app / NAME
    info = plistlib.loads((app / "Info.plist").read_bytes())
    expected = {
        "CFBundleExecutable": NAME,
        "CFBundleIdentifier": "org.pulseproject.personal",
        "CFBundleShortVersionString": "0.5.0",
        "CFBundleVersion": "5",
        "MinimumOSVersion": "17.0",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "CFBundlePackageType": "APPL",
        "UIDeviceFamily": [1],
    }
    require(
        all(info.get(key) == value for key, value in expected.items()),
        "Unexpected product metadata",
    )
    require(
        "arm64" == output("/usr/bin/lipo", "-archs", executable)
        and "Mach-O 64-bit executable arm64" in output("/usr/bin/file", executable),
        "Unexpected executable",
    )
    commands = output("/usr/bin/otool", "-l", executable)
    require(
        not any(app.rglob("*.mobileprovision"))
        and not any(app.rglob("_CodeSignature"))
        and all(
            key not in commands
            for key in ["LC_CODE_SIGNATURE", "__entitlements", "__info_plist_ent", "__ents_der"]
        ),
        "Unexpected signature, entitlements or provisioning profile",
    )
    libraries = output("/usr/bin/otool", "-L", executable)
    # Owner-authorized on 2026-11-29: read-only Apple Health. Cloud, calendar and reminders stay out.
    require(
        "HealthKit.framework" in libraries
        and all(name not in libraries for name in ["CloudKit.framework", "EventKit.framework"]),
        "Unexpected capability linkage",
    )
    require(
        bool(info.get("NSHealthShareUsageDescription"))
        and "NSHealthUpdateUsageDescription" not in info,
        "Apple Health access must be read-only and explained",
    )
    declarations = plistlib.dumps(info).lower()
    require(
        all(
            key not in declarations
            for key in [b"icloud", b"ubiquit", b"cloudkit", b"nscalendar", b"nsreminder"]
        ),
        "Unexpected capability declaration",
    )
    entitlements = plistlib.loads((root / "apps" / NAME / (NAME + ".entitlements")).read_bytes())
    require(
        entitlements == {"com.apple.developer.healthkit": True},
        "Entitlements must request read-only HealthKit and nothing else",
    )
    binary = executable.read_bytes()
    require(
        all(key not in binary for key in (b"PULSE_PERSONAL_NOW", b"PULSE_PERSONAL_TIME_ZONE")),
        "Simulator clock controls found in Release",
    )
    require(
        all(
            key not in binary
            for key in (
                b"PULSE_PERSONAL_HEALTH",
                b"pulse-personal.synthetic-health",
                b"PULSE_PERSONAL_SEED",
                b"PULSE_PERSONAL_TWO_APPS",
                b"PULSE_PERSONAL_APPEARANCE",
                b"seed-plan-",
            )
        ),
        "Generated Health reader or design-review controls found in Release",
    )
    # Owner-approved metric list of 2026-12-03: routes, location, ECG, heart alerts, reproductive health,
    # alcohol and sleep apnea are never read.
    require(
        all(
            key not in binary
            for key in (
                b"SyntheticMetrics",
                b"WorkoutRoute",
                b"Electrocardiogram",
                b"MenstrualFlow",
                b"SleepApneaEvent",
                b"BreathingDisturbances",
                b"BloodAlcohol",
                b"AlcoholicBeverages",
                b"IrregularHeartRhythm",
                b"AtrialFibrillation",
            )
        ),
        "Generated metrics or an excluded Health type found in Release",
    )
    require((app / "Assets.car").stat().st_size > 0, "Missing compiled offline assets")
    catalog = (app / "ExerciseCatalog.v1.json").read_bytes()
    require(
        catalog == (root / "apps/PulseDemo/Resources/ExerciseCatalog.v1.json").read_bytes(),
        "Packaged catalog differs from source",
    )
    content = json.loads(catalog)
    require(
        content["schemaVersion"] == 1
        and content["catalogVersion"] == "1.0.0"
        and len(content["exercises"]) > 0,
        "Unexpected local catalog",
    )
    return dict(
        status="PASS",
        target=NAME,
        bundle=expected["CFBundleIdentifier"],
        version=expected["CFBundleShortVersionString"],
        build=expected["CFBundleVersion"],
        executable_sha256=hashlib.sha256(binary).hexdigest(),
        architecture="arm64",
        configuration="Release",
        destination="generic iOS",
        xcode=output("/usr/bin/xcodebuild", "-version").splitlines(),
        sdk=output("/usr/bin/xcrun", "--sdk", "iphoneos", "--show-sdk-version"),
        outbound_ip_denied=True,
        signed=False,
        provisioned=False,
        device_contacted=False,
        healthkit_declared=True,
        healthkit_read_only=True,
        excluded_health_types_present=False,
        synthetic_health_reader_present=False,
        design_review_controls_present=False,
        icloud_declared=False,
        eventkit_declared=False,
        simulator_clock_literals_present=False,
        catalog_version=content["catalogVersion"],
        offline_exercises=len(content["exercises"]),
        catalog_sha256=hashlib.sha256(catalog).hexdigest(),
        compiled_assets=True,
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", type=Path, default=Path(__file__).resolve().parents[3])
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="pulse-personal-release-") as directory:
        receipt = verify(args.source_root.resolve(), Path(directory))
    print(json.dumps(receipt, indent=2, sort_keys=True))

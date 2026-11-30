# Pulse Demo

Pulse Demo is the synthetic walkthrough for Pulse. It includes flexible training, workout and strength logging, health evidence, morning check-ins, weekly review, weigh-ins, meals, habits, generated photos and a factual assistant. It writes sample workouts to SQLite in the app container through the [WorkoutLog store](../../modules/WorkoutLog/README.md). The default log includes sample sessions for recents and one sample Apple Watch workout awaiting review. The Watch label identifies the source represented by the fixture.

## Open and build

Open `PulseDemo.xcodeproj` and select the **PulseDemo** scheme. The project compiles against the existing iOS SDK and the workout module source in the repo. `project.yml` describes the targets. When changing the target layout, regenerate the project with the installed XcodeGen using `xcodegen generate --spec project.yml` from this directory.

Build for an iPhone without signing from the repository root:

```sh
xcodebuild -project apps/PulseDemo/PulseDemo.xcodeproj -scheme PulseDemo \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

For a simulator run, select an installed iPhone simulator. The same scheme contains the UI test target. Every test launches with its own synthetic data ID and keeps that ID across relaunches. A normal run uses the app's sandbox data.

To run the full suite, substitute the ID from `xcrun simctl list devices booted` and run from the repository root:

```sh
xcodebuild -project apps/PulseDemo/PulseDemo.xcodeproj -scheme PulseDemo \
  -destination 'platform=iOS Simulator,id=SIMULATOR_ID' \
  -disableAutomaticPackageResolution -skipPackageUpdates -parallel-testing-enabled NO test
```

## Sample imports

Open **Today → Import sample workouts** and choose a scenario. **Import samples** runs the local fixture reader. The result reports additions, repeats and issues. Return to Today to confirm a workout from the review queue. A confirmed workout appears in History.

Run these commands from this app directory to check the importer and synthetic archive on macOS:

```sh
python3 ImportTests/run_workout_import_checks.py
python3 ImportTests/run_workout_archive_checks.py
```

## Sample health evidence

Open **Conditioning → Sources & Coverage → Read sample evidence**. The initial read loads six synthetic source families. Conditioning plots the actual Cardio Fitness observations over a fixed February 2035 window. Open an observed estimate or a family in Sources & Coverage for its values, units, dates and provenance.

Use the sample controls to replay the initial read, apply late and replacement samples, then remove the latest Cardio Fitness sample. The empty-read, unavailable-source and clock scenarios demonstrate coverage separately from the time a sample was recorded. A synthetic workout with exact source timing also appears in Today for review.

Run the standalone checks from this directory:

```sh
python3 HealthEvidenceTests/run_health_evidence_checks.py
python3 HealthEvidenceTests/run_health_evidence_checks.py --benchmark
```

**Conditioning → Browse evidence periods** reads 7, 30, 90 or 365 calendar days from the stored sample ledger. Open a family to inspect the source observations.

## Plan a flexible sample week

Open **Today → Plan training**. Add or edit a free window, set the requested sessions and generate suggestions. Accept a session to reserve its time. Move it to another compatible window if the week changes. **Log plan** opens the normal workout editor and links the saved workout to its plan.

From this directory, run the storage lifecycle checks:

```sh
python3 TrainingPlanTests/run_training_plan_lifecycle.py
```

## Check in with Sleep & Energy

Open **Today → Sleep & Energy** to record an energy rating in the fixed sample week. Bedtime and wake estimates can each be saved or cleared. The week exposes unreported and upcoming days. Save a correction and reopen the diary to see the latest version.

Tap **Review** next to **This week** in the diary to see how many elapsed mornings had a rating, the reported energy counts and the optional estimate coverage. Open a dated morning from the review to inspect or correct its source.

Run the deterministic review projection check from this directory:

```sh
(
  scratch="$(mktemp -d -t pulse-weekly-summary)"
  trap 'rm -r "$scratch"' EXIT
  xcrun swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    -module-cache-path "$scratch/cache" \
    ../../modules/WorkoutLog/Sources/WorkoutDomain.swift \
    ../../modules/WorkoutLog/Sources/WorkoutSetTypes.swift \
    ../../modules/WorkoutLog/Sources/HealthEvidence.swift \
    ../../modules/WorkoutLog/Sources/SleepEnergyDomain.swift \
    Sources/WeeklyDiarySummary.swift WeeklyDiaryTests/WeeklyDiarySummaryChecks.swift \
    -o "$scratch/weekly-summary"
  "$scratch/weekly-summary"
)
```

## Rehearse the private seven mornings

Open **Today → Sleep & Energy → Private pilot rehearsal**. Choose one of seven sample mornings. **Data controls** creates an encrypted local recovery copy, restores a copy into an empty rehearsal and removes each stored copy on confirmation.

Run the two standalone storage suites from this directory:

```sh
python3 -B PrivatePilotTests/run_private_pilot_vault_checks.py
python3 -B PrivatePilotTests/run_pilot_file_boundary.py
```

## Inspect the weekly review

Open **Today → Weekly Review**. Follow the review items to the underlying records, or pick a date under **Week by day**. The overview identifies the sample week, its elapsed dates and any source that could not be read. It uses the normal sample stores and excludes the private pilot.

From this directory, run the native consistency checks:

```sh
python3 -I -B -S WeeklyReviewTests/run_weekly_review_read_checks.py
python3 -I -B -S WeeklyReviewTests/run_weekly_review_read_checks.py --suite projection
```

## Record body progress

Open **Today → Body Progress → Add weigh-in**. Enter a generated reading with its unit and measured time. The display unit applies to the graph and list. Open a row to see or correct its original value, or choose **Remove weigh-in** for that active row.

## Record a meal

Open **Today → Meal Journal**. Add a meal in your own words or start from a frequent entry. Pick the date, label and local time. Opening a saved meal shows its actual text and repeat source.

## Record habits and strength sets

Open **Today → Habits** to mark or clear a dated check-in. Archive keeps earlier observations readable. Open **Today → Log workout** to add optional sets with exact or reported-range reps and independent load. **Strength templates** previews catalog-backed examples and opens a draft.

## Find an exact saved fact with Ask Pulse

Open **Today → Ask Pulse**. Choose an example or ask about dated workouts, morning energy or weight in English or Spanish. Open a matching result to see its source and revision. A proposed entry stays visible as a draft until the owner reviews the normal journal.

## Confirm availability and try generated photos

Open **Today → Plan training → Weekly availability** to confirm dated windows, explicitly close a day or preview options from saved entries. Earlier dates can be inspected. The existing training planner is where accepted workouts are recorded.

Open **Today → Photo Journal** for a generated image, or enter from a saved meal or weigh-in to attach an exact reference.

## Check the catalog and storage on Mac

From this directory, run the standalone catalog and store checks with the Xcode toolchain:

```sh
(
  scratch="$(mktemp -d -t pulse-catalog-check)"
  trap 'rm -r "$scratch"' EXIT
  xcrun swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/cache" \
    Sources/ExerciseCatalog.swift CatalogTests/ExerciseCatalogChecks.swift \
    -o "$scratch/catalog-checks"
  "$scratch/catalog-checks" Resources/ExerciseCatalog.v1.json
)
python3 CatalogTests/run_workout_catalog_storage_checks.py
```

The storage check creates temporary synthetic databases from the checked-in v1 fixture and the current schema. It exercises old receipt replay, migration, new identities and correction through new store connections.

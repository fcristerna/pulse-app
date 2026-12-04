# Pulse Personal

Open PulsePersonal.xcodeproj and run the **PulsePersonal** scheme. The first launch opens an empty on-device journal. Today shows the device's local date and named time zone. Add a workout, record a weigh-in or check in with morning energy. Bedtime and wake time are optional estimates.

History opens each saved workout for correction. Select **Week → Previous week** to reopen a session from last week. A correction updates the same session ID. Saving an unchanged workout returns to the list without creating a revision. A session moved across Monday appears in its corrected week.

## Plan around a class

In **Week → Schedule & availability**, select a local day and confirm when you can train. Add any class that blocks part of that window. Use **Find a session** to see a proposal for your chosen activity and duration. If a class gets cancelled, mark it cancelled and find a new session. **Accept session** saves the time you picked.

When you train, open the accepted session from **Week**, choose **Log this workout** and select exercises from the catalog. You can keep reps and load empty. Pulse records the actual start separately from the planned time. Reopen the completed session to edit its linked workout.

## Storage and time

Pulse Personal has the bundle ID `org.pulseproject.personal`. SQLite stores for workouts and plan links, class occurrences, availability, weight and morning check-ins live inside its Application Support directory. The directory is excluded from backup. The device build requests complete file protection. Opening or updating these records requires no sign-in or Health permission. Hardware lock behavior still needs an iPhone check.

The app reads the current clock and time zone when it opens, becomes active, or receives a system time change. Weeks start on Monday. Workouts use their start instant in the current viewing zone. Weight readings and morning entries keep the local date supplied at capture. Sleep estimates use the morning's recorded zone. Days without an entry stay blank.

The separate Pulse Demo bundle owns its sample data. The apps compile the same workout domain and share the read-only exercise catalog, picker and artwork. Each app has its own files and preferences.

## Pulse for Mac

The **PulseMac** scheme builds Pulse for Mac. It shows Today, Trends, History and Data health from a private, read-only copy of the iPhone stores. On the iPhone, turn on **Data health → Your Mac → Copy to my Mac**. The Mac job in `Replica/replica.py` takes the copy through Xcode while the iPhone is unlocked nearby.

## Reproduce on a Mac

From the repository root, run both native SQLite scenarios with the installed Swift toolchain.

```sh
bash apps/PulsePersonal/Tests/run-journal.sh
bash apps/PulsePersonal/Tests/run-planning.sh
bash apps/PulsePersonal/Tests/run-replica.sh
```

For the UI journey, use the checked-in Xcode project and an installed iPhone 17 simulator runtime for iOS 26.5. The script creates and deletes its own simulator and temporary build directory. The journal and planning suites run separately, each with a fresh Personal container. Supply a new absolute directory for the logs, both XCTest summaries and screenshots. To select another installed runtime or device type, set `PULSE_TEST_RUNTIME` or `PULSE_TEST_DEVICE_TYPE` to its CoreSimulator identifier.

```sh
bash apps/PulsePersonal/Tests/run-simulator.sh "$TMPDIR/pulse-personal-evidence-$(date +%s)"
```

The fixed clock used in the journey exists only in Debug simulator builds. A separate test opens the same app with its ordinary clock and compares the date and zone shown on Today to the simulator's own values.

To verify the unsigned device build using the local iOS SDK, run `python3 apps/PulsePersonal/Tests/verify_release.py` from the repository root. The check reports the bundle ID, architecture, catalog and absence of simulator clock controls in the executable.

To regenerate the project after changing source groups or settings, run `xcodegen generate` from this directory.

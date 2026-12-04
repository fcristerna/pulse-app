# Pulse

An offline-first iPhone app for logging workouts, planning training and following my own Apple
Health data. Everything is stored on the phone in SQLite: no account, no server and no network
calls. A small Mac app shows the same numbers from a read-only copy.

The screenshots use generated data in throwaway simulators with a fixed clock (so some
dates lie in the future), never my own health data.

| Trends | Resting heart rate | Imported workout | Demo: Today |
|---|---|---|---|
| ![Trends: health data status and recovery metrics](docs/screenshots/trends.png) | ![Resting heart rate compared with the usual range](docs/screenshots/resting-heart-rate.png) | ![A workout read from Apple Health](docs/screenshots/imported-workout.png) | ![Demo app: today's sample log](docs/screenshots/demo-today.png) |

## Why I built it

I have personal goals for fitness, health and habits, and I wanted a tool that holds me to
them. Building it myself left me no excuses. It is a separate app from my day-to-day planner
(Grove OS) because training and health deserve their own focus.

## What is here

| Folder | What it is |
|---|---|
| `apps/PulsePersonal` | The version I use on my iPhone (installed since December 2026). Workouts, weigh-ins, morning check-ins and a weekly training plan; Apple Health sync; a review of imported workouts; Trends with week, month, six-month and year charts. |
| `apps/PulsePersonal/Mac` | Pulse for Mac (0.6.0): Today, Trends, History and Data health from a read-only copy of the iPhone stores. A Mac job (`apps/PulsePersonal/Replica`) takes the copy through Xcode's device service while the iPhone is unlocked nearby. |
| `apps/PulseDemo` | A walkthrough with synthetic data: workout and strength logging, planning, weekly review, meals, habits and Ask Pulse. |
| `modules/WorkoutLog` | The shared workout store: sessions with revisions in SQLite, and a receipt for each command so a retried save is not applied twice. |
| `modules/FactualAssistant` | Ask Pulse: answers questions in English or Spanish about saved workouts, morning energy and weight by matching them to stored records, with no network and no language model. |
| `apps/PulseHealthPreview` | An early experiment that reads Apple Health in the foreground. |
| `prototypes/workout-log` | A browser prototype (plain JavaScript) of the first recording flow. |

## Design choices

- **Incremental Apple Health sync.** Pulse asks HealthKit only for what changed since the last
  anchor, applies deletions, and never reports a partial history as up to date. If the app is
  killed in the middle of a sync, the next run recovers.
- **Usual range, not diagnosis.** Resting heart rate and HRV are compared with the middle half of
  my own daily values over the previous 28 days. The app says it is not a health assessment.
- **Data stays on the device.** The stores live in the app's Application Support folder, which is
  excluded from backup.
- **One writer.** Only the iPhone writes. The Mac receives a snapshot and accepts it only when
  every store matches its size, digest and schema; it never writes back.

## What went wrong along the way

- **Workouts counted twice.** My Apple Watch and another app sometimes recorded the same
  workout, so it showed up twice. Pulse now proposes combining them, counts the workout once,
  names the app behind each total and lets me undo the merge.
- **The app stopped opening every 7 days.** With a free Apple developer account, a personal
  build expires after a week. I added a renewal step (`apps/PulsePersonal/Renewal`) that
  re-signs and reinstalls the same version.

## Tests

Run on a Mac with Xcode, from the repository root:

```sh
bash apps/PulsePersonal/Tests/run-journal.sh       # journal checks
bash apps/PulsePersonal/Tests/run-planning.sh      # planning scenario
bash apps/PulsePersonal/Tests/run-health-sync.sh   # sync, review, Trends and Mac copy checks
bash apps/PulsePersonal/Tests/run-replica.sh       # the Mac copy job
bash apps/PulsePersonal/Tests/run-renewal.sh       # the signing renewal
bash modules/WorkoutLog/Tests/verify.sh            # store checks; some kill the process mid-save
```

The simulator UI suites (`apps/PulsePersonal/Tests/run-simulator.sh`) need an installed iPhone
simulator runtime; they were not re-run for this copy.

## About this repository

- This is a public copy of my private repository, with personal data removed. History starts
  on 29 Nov 2026.
- Not included: my design notes, research experiments and release evidence (they hold run
  databases and recordings), nor two checks that compare against that research code.
- The exercise illustrations were removed because their source and license were not recorded;
  the Demo shows exercises without a picture.

© 2026 Luis Fernando Cristerna. Shared to be read; no license is granted.

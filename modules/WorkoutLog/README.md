# Pulse workout log

The Swift module persists the workout log contract to SQLite. It contains the workout rules, storage and history query. A local synthetic CLI exercises the same public store used by a future app.

## Test locally

Use the installed Xcode SDKs and system Python. From the repo root, run:

```sh
bash modules/WorkoutLog/Tests/verify.sh
```

The script compiles the module for the arm64 iPhone target, builds the Mac CLI and runs the independent fixtures against temporary databases. The build files, SQLite files and module cache are removed when the run ends. No device access or dependencies are needed.

## App boundary

- Create a typed `WorkoutCommand` with its factory or decode and validate one from JSON. The four command kinds correspond to manual save, observation receipt, observation review and correction. The store treats an absent nullable value and explicit null as the same typed value.
- Open `WorkoutStore(file:)` with an app-owned database URL and use the store from one serial owner. The store also coordinates separate database connections with SQLite's writer transaction.
- Use `apply` to save a command. Its result supplies the session ID and the revision originally acknowledged. Use the same command ID and payload after an unknown outcome. A new edit needs a new command ID and the revision the user edited.
- Use `log(limit:offset:)` for current history and the review inbox. The default is the newest 50 entries per state. Use `revisions(sessionId:)` for audit detail. Requests made after another writer commits may see a newer history snapshot.
- The test CLI adds deterministic pause points around the commit so the fixture can terminate a real process. That diagnostic interface belongs to the test target.

## Storage

The first open initializes the schema with an application ID and version in one transaction. An existing version 1 database can reopen. An unrelated schema or unsupported version is rejected. The earlier web prototype kept its records in memory, so there is nothing to migrate from it.

A `BEGIN IMMEDIATE` transaction checks previous receipts and the current revision, appends any new state and writes the receipt. It returns success after commit. The canonical typed request hash identifies a conflicting reuse of the same command ID. The receipt points to the original accepted revision. A unique source and external ID attach incoming Watch observations to the original record even when a fresh command ID is used. Each correction adds a revision under the same session ID. The history query uses the latest row per session and sorts normalized UTC text to retain exact chronological order and break equal-time ties by ID.

Workout time, arrival time for Watch observations and the time recorded in the database transaction have separate fields. The source summary stays with the session, while personal exercise and effort details belong to revisions. Optional values remain unknown when omitted. The app still needs to choose its protected data directory, manage consent and surface save errors and retry.

# A&Z Cupboard

A native SwiftUI cupboard tracker, seven-day lunch/dinner planner, shared reminders and annual leave tracker for two iPhones, with optional recipe links, a small Vercel API and transactional Postgres sync. The production website was retired during the native cutover on 14 August 2026.

## Why the sync layer changed

The original web app stores an in-memory client outbox and replays an ever-growing Vercel Blob event log. A force quit can lose an unsent command, a lost response can apply a retry twice, and simultaneous whole-item updates can silently overwrite one another.

The native app instead uses:

- SwiftData for a durable on-device base snapshot and pending command outbox
- a stable command ID for exactly-once retry behaviour
- atomic quantity deltas, so two simultaneous `+` taps both count
- revision-checked field edits and explicit conflict choices
- tombstones for safe delete and restore
- monotonic household revisions, with pending local changes reprojected over every pull
- an activity and recovery screen

No sign-in is required. Anyone who can reach the API uses the same household, matching the intended private-link setup.

## Native app

Requirements: Xcode 26 or later, XcodeGen, and an iOS 18 or later target.

```bash
cd ios
xcodegen generate
xcodebuild \
  -project Cupboard.xcodeproj \
  -scheme Cupboard \
  -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  build
```

The app bundle ID is `com.zacellis.cupboard`. Simulator builds need no signing. Physical installs require an Apple Development team with automatic signing selected in Xcode.

`-UITestMode` switches the app to an in-memory fixture API. UI tests therefore cannot read or change production cupboard values.

### Reminders and leave

Reminders are separated by person and priority, with an optional due date. Assign to Zac, Adiba or Both. A shared task appears in both lists but has one completion state. Due dates are organisational labels, not scheduled notifications.

Leave supports individual leave-year dates, working weekdays, UK bank-holiday regions, half days, cross-year bookings, undated reservations and explicit annual allowance adjustments. An opening balance can record days already deducted for future bookings so those bookings are not counted twice. Carryover is an explicit year adjustment, not an automatic policy.

Planning uses a separate atomic on-device file for its cache, pending commands and conflict details; it does not change the existing Cupboard/Meals SwiftData schema. Saves are queued immediately, uploaded after a short debounce, and refreshed every five seconds while a planning tab is active. Conflicts and rejected changes remain reviewable without blocking unrelated records.

The bundled bank-holiday dates come from [GOV.UK](https://www.gov.uk/bank-holidays.json). Years beyond the bundled coverage are flagged as incomplete. Refresh this resource before relying on later years.

Apply `database/002_planning.sql` to add planning storage. Household-specific imports must be kept outside this public repository. `test/fixtures/planning-seed.sql` is synthetic test data only; never import it into a live household.

Apply `database/003_shared_reminders.sql` after `002` for shared assignments. The optional `shared` boolean keeps `person` compatible with older apps. New clients send explicit true/false; older-client edits that omit the flag preserve the saved assignment.

The optional Debug-only `-UITestPlanningAPIURL` argument accepts loopback URLs only, and requires `-UITestMode`. It isolates Cupboard/Meals in fixtures while testing Planning through a local API backed by a disposable database branch. The network UI test requires the explicit `x-cupboard-test-api: isolated-planning` response header and otherwise skips.

### Install with TestFlight

The App Store Connect record is **Shared Cupboard List** (Apple ID `6801681892`).
The installed app name remains **A&Z Cupboard**. Both family members belong to
the internal **Family** TestFlight group, which automatically receives new
builds and does not require App Review.

To upload a new build, increment `CURRENT_PROJECT_VERSION` in
[`ios/project.yml`](ios/project.yml), regenerate the Xcode project, then archive
and upload:

```bash
cd ios
xcodegen generate
xcodebuild archive \
  -project Cupboard.xcodeproj \
  -scheme Cupboard \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath /tmp/CupboardTestFlight.xcarchive \
  -allowProvisioningUpdates
xcodebuild -exportArchive \
  -archivePath /tmp/CupboardTestFlight.xcarchive \
  -exportPath /tmp/CupboardTestFlightUpload \
  -exportOptionsPlist ExportOptions-TestFlight.plist \
  -allowProvisioningUpdates
```

Apple processes each uploaded build before it becomes available in TestFlight.
TestFlight builds expire after 90 days, so upload a replacement before the
current build expires.

### Install directly from Xcode

1. Open `ios/Cupboard.xcodeproj` in Xcode.
2. Connect and unlock the iPhone, then accept **Trust This Computer** if asked.
3. Select the **Cupboard** scheme and the connected iPhone as the run destination.
4. In **Signing & Capabilities**, leave automatic signing enabled and select the configured development team.
5. Press **Run** or `⌘R`. Repeat these steps for the second iPhone.

This is a direct development install and does not require App Store submission.
TestFlight is the normal family distribution route because it does not require
Developer Mode on either iPhone. Do not add `-UITestMode` when installing the
real app because that launch argument intentionally uses disposable fixture
data.

## V2 sync API

The V2 endpoints are:

- `GET /api/v2/cupboard`
- `POST /api/v2/cupboard-command`
- `GET /api/v2/cupboard-activity`
- `GET /api/v2/meals`
- `POST /api/v2/meal-command`
- `GET /api/v2/planning`
- `POST /api/v2/planning-command`

Provision a dedicated Neon Postgres resource through the Vercel Marketplace, apply [`database/001_cupboard_sync.sql`](database/001_cupboard_sync.sql), and set:

```bash
DATABASE_URL=...
CUPBOARD_HOUSEHOLD_ID=az-cupboard
```

The legacy Blob endpoint remains separate during rollout. Do not point tests at the production API.

## Safe migration

First validate an export without writing to a database:

```bash
node scripts/migrate-cupboard-v2.mjs /absolute/path/to/cupboard-backup.json
```

At cutover, stop legacy writes, take a fresh export, apply the database migration, then run the same command with `--apply`, `DATABASE_URL`, a stable `CUPBOARD_MIGRATION_ID`, and the target `CUPBOARD_HOUSEHOLD_ID`. The script verifies the imported count and a canonical SHA-256 of every item field before reporting success.

## Tests

```bash
npm install
npm test
npm run build

xcodebuild test \
  -project ios/Cupboard.xcodeproj \
  -scheme Cupboard \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5'
```

The Node suite runs the real Postgres migration and transaction function inside local PGlite. It covers deduplication, concurrent quantity changes, non-overlapping edits, conflicts, tombstones and invalid-command rollback.

## Legacy website retirement

The production website now shows a retirement notice and `/api/cupboard-state`
returns HTTP 410, preventing old browser tabs from writing to the obsolete Blob
state. The retirement page can read and download the old local browser copy,
on that device only, to recover changes that the faulty legacy sync never sent.

The initial 40-item migration was byte-for-byte correct against the final server
export, but live family testing established that this server export was already
incomplete. On 15 August 2026 the retained 65-item July backup was selected as
the authoritative source and merged with the 11 items found only in the current
V2 snapshot. Production was backed up before the first command and independently
verified afterwards at revision 105 with 76 active items, no deleted items and
canonical SHA-256
`c6c6447a712845d9257d636a2e85f58a68c13e1c8c19c485218142d3a64280e3`.
Salt and Kitchen roll are both present. The complete receipt is in the external
Cupboard Backups audit file.

Create the item-by-item review plan with the freshest source first:

```bash
node scripts/plan-cupboard-recovery.mjs \
  /absolute/path/to/browser-recovery.json \
  /absolute/path/to/current-v2-snapshot.json \
  /absolute/path/to/older-backup.json
```

The planner reconciles regenerated IDs by a unique normalised item name, reports
every field difference and refuses ambiguous duplicate names. The separate apply
script is dry-run-only unless `--apply` is supplied. Applying also requires the
reviewed canonical hash, a stable recovery ID, a new absolute backup path and
either `DATABASE_URL` or `CUPBOARD_RECOVERY_API_URL`. It writes that immutable
pre-recovery backup before the first command, never deletes an item, uses
idempotent V2 commands and verifies the exact final active count and hash.

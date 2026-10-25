import { readFile } from "node:fs/promises";
import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import { PGlite } from "@electric-sql/pglite";
import { neonConfig } from "@neondatabase/serverless";
import { validPlanningCommand } from "../api/_planning-core.js";
import planningHandler from "../api/v2/planning.js";
import commandHandler from "../api/v2/planning-command.js";

let db;
const migration = new URL("../database/002_planning.sql", import.meta.url);
const sharedReminderMigration = new URL("../database/003_shared_reminders.sql", import.meta.url);
// Synthetic sample records only. The private user import stays outside this repo.
const seed = new URL("./fixtures/planning-seed.sql", import.meta.url);

before(async () => {
  db = new PGlite();
  await db.exec(await readFile(new URL("../database/001_cupboard_sync.sql", import.meta.url), "utf8"));
  await db.exec(await readFile(migration, "utf8"));
  await db.exec(await readFile(sharedReminderMigration, "utf8"));
});
after(async () => { await db?.close(); });

const reminder = (changes = {}) => ({ title: "Book dentist", person: "zac", priority: "normal", completed: false, dueDate: null, ...changes });
const settings = (changes = {}) => ({ person: "zac", employer: "", annualDays: 30, yearStartMonth: 9, yearStartDay: 1,
  workdays: [1, 2, 3, 4, 5], bankHolidayRegion: "england-and-wales", bankHolidaysExtra: true,
  allowanceOverrides: [], openingBalances: [], ...changes });
const booking = (changes = {}) => ({ title: "Holiday", people: ["zac", "adiba"], startDate: "2026-12-07", endDate: "2026-12-11",
  halfDay: false, reservedDays: null, reservedYearStart: null, ...changes });
function command(changes = {}) {
  return { household: `planning-${crypto.randomUUID()}`, id: crypto.randomUUID(), deviceId: "test-phone", deviceName: "Test phone",
    kind: "put", recordId: crypto.randomUUID(), recordKind: "reminder", baseRevision: null,
    payload: reminder(), createdAt: "2026-10-25T12:00:00Z", ...changes };
}
async function applyIn(database, c) {
  const result = await database.query("SELECT planning_apply_command($1,$2::uuid,$3,$4,$5,$6,$7,$8::bigint,$9::jsonb,$10::timestamptz) AS result",
    [c.household, c.id, c.deviceId, c.deviceName, c.kind, c.recordId, c.recordKind, c.baseRevision, JSON.stringify(c.payload ?? null), c.createdAt]);
  return result.rows[0].result;
}
async function apply(c) { return applyIn(db, c); }
async function snapshot(household) {
  return (await db.query("SELECT planning_snapshot($1) AS snapshot", [household])).rows[0].snapshot;
}

test("planning migration is rerunnable and an empty snapshot is read-only", async () => {
  await db.exec(await readFile(migration, "utf8"));
  await db.exec(await readFile(sharedReminderMigration, "utf8"));
  await db.exec(await readFile(sharedReminderMigration, "utf8"));
  const value = await snapshot("empty-household");
  assert.equal(value.revision, 0);
  assert.deepEqual(value.records, []);
  assert.ok(Number.isFinite(Date.parse(value.serverTime)));
  assert.equal((await db.query("SELECT count(*)::int AS n FROM planning_households WHERE id='empty-household'")).rows[0].n, 0);
});

test("shared reminder migration upgrades existing legacy records and receipts without rewriting them", async () => {
  const upgradeDb = new PGlite();
  try {
    await upgradeDb.exec(await readFile(migration, "utf8"));
    const legacy = command();
    const original = await applyIn(upgradeDb, legacy);
    const before = (await upgradeDb.query("SELECT planning_snapshot($1) AS value", [legacy.household])).rows[0].value;
    await upgradeDb.exec(await readFile(sharedReminderMigration, "utf8"));
    await upgradeDb.exec(await readFile(sharedReminderMigration, "utf8"));
    const after = (await upgradeDb.query("SELECT planning_snapshot($1) AS value", [legacy.household])).rows[0].value;
    assert.equal(after.revision, before.revision);
    assert.deepEqual(after.records, before.records);
    assert.deepEqual(await applyIn(upgradeDb, legacy), original);
    const shared = await applyIn(upgradeDb, command({ household: legacy.household, recordId: legacy.recordId,
      baseRevision: 1, payload: reminder({ shared: true }) }));
    assert.equal(shared.status, "accepted");
    assert.equal(shared.record.payload.shared, true);
    assert.equal(shared.record.revision, 2);
  } finally { await upgradeDb.close(); }
});

test("shared reminders keep a legacy-compatible person and absent flags remain optional", async () => {
  for (const person of ["zac", "adiba"]) {
    const c = command({ payload: reminder({ person, shared: true }) });
    const result = await apply(c);
    assert.equal(result.status, "accepted");
    assert.equal(result.record.payload.person, person);
    assert.equal(result.record.payload.shared, true);
    assert.deepEqual((await snapshot(c.household)).records[0].payload, c.payload);
  }
  const legacy = command();
  const legacyResult = await apply(legacy);
  assert.equal(Object.hasOwn(legacyResult.record.payload, "shared"), false);
  const personal = await apply(command({ payload: reminder({ shared: false }) }));
  assert.equal(personal.record.payload.shared, false);
});

test("legacy completion and edits preserve shared assignment, while explicit false clears it", async () => {
  const first = command({ payload: reminder({ shared: true }) });
  await apply(first);
  const complete = await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 1,
    payload: reminder({ completed: true }) }));
  assert.equal(complete.status, "accepted");
  assert.equal(complete.record.payload.completed, true);
  assert.equal(complete.record.payload.shared, true);
  const edit = await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 2,
    payload: reminder({ person: "adiba", title: "Edited by an older client", completed: true }) }));
  assert.equal(edit.record.payload.shared, true);
  assert.equal(edit.record.payload.person, "adiba");
  const unassign = await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 3,
    payload: reminder({ person: "adiba", shared: false }) }));
  assert.equal(unassign.status, "accepted");
  assert.equal(unassign.record.payload.shared, false);
  const legacyAfter = await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 4,
    payload: reminder({ person: "adiba", completed: true }) }));
  assert.equal(legacyAfter.record.payload.shared, false);
  assert.equal((await snapshot(first.household)).revision, 5);
});

test("shared reminder CAS, conflict receipts and explicit retries do not lose assignments", async () => {
  const first = command();
  await apply(first);
  const assign = await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 1,
    payload: reminder({ shared: true }) }));
  const staleLegacy = command({ household: first.household, recordId: first.recordId, baseRevision: 1,
    payload: reminder({ completed: true }) });
  const conflict = await apply(staleLegacy);
  assert.equal(conflict.status, "conflict");
  assert.deepEqual(conflict.record, assign.record);
  assert.equal(conflict.record.payload.shared, true);
  const retry = { ...staleLegacy, id: crypto.randomUUID(), baseRevision: 2 };
  const retried = await apply(retry);
  assert.equal(retried.status, "accepted");
  assert.equal(retried.record.payload.shared, true);
  assert.equal(retried.record.payload.completed, true);
  assert.deepEqual(await apply(staleLegacy), conflict);
  await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 3,
    payload: reminder({ shared: false }) }));
  assert.deepEqual(await apply(retry), retried);
  assert.deepEqual(await apply(staleLegacy), conflict);
  const current = await snapshot(first.household);
  assert.equal(current.revision, 4);
  assert.equal(current.records[0].payload.shared, false);
});

test("shared reminder flags reject non-booleans and person both remains invalid", async () => {
  for (const shared of [null, 0, 1, "true", "false", {}, []]) {
    const invalid = command({ payload: reminder({ shared }) });
    await assert.rejects(apply(invalid), /Invalid planning details/);
    assert.equal((await snapshot(invalid.household)).revision, 0);
    assert.equal((await snapshot(invalid.household)).records.length, 0);
    assert.equal((await db.query("SELECT count(*)::int AS n FROM planning_commands WHERE household_id=$1", [invalid.household])).rows[0].n, 0);
  }
  await assert.rejects(apply(command({ payload: reminder({ person: "both", shared: true }) })), /Invalid planning details/);
  const first = command({ payload: reminder({ shared: true }) });
  await apply(first);
  await assert.rejects(apply(command({ household: first.household, recordId: first.recordId, baseRevision: 1,
    payload: reminder({ shared: "false" }) })), /Invalid planning details/);
  assert.equal((await snapshot(first.household)).records[0].payload.shared, true);
  assert.equal((await snapshot(first.household)).revision, 1);
});

test("shared reminder deletion retains its flag and tombstone without resurrection", async () => {
  const first = command({ payload: reminder({ shared: true }) });
  await apply(first);
  const deletion = command({ household: first.household, recordId: first.recordId, baseRevision: 1,
    kind: "delete", payload: undefined });
  const deleted = await apply(deletion);
  assert.equal(deleted.record.deleted, true);
  assert.equal(deleted.record.payload.shared, true);
  assert.deepEqual(await apply(deletion), deleted);
  const resurrect = await apply(command({ household: first.household, recordId: first.recordId, payload: reminder({ shared: false }) }));
  assert.equal(resurrect.status, "conflict");
  assert.deepEqual(resurrect.record, deleted.record);
});

test("accepted retries return the original result, never increment or overwrite", async () => {
  const first = command();
  const accepted = await apply(first);
  assert.equal(accepted.status, "accepted");
  assert.equal(accepted.revision, 1);
  assert.equal(accepted.record.revision, 1);
  assert.equal(accepted.record.deleted, false);
  const changed = await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 1, payload: reminder({ title: "New title" }) }));
  assert.equal(changed.revision, 2);
  assert.deepEqual(await apply(first), accepted);
  assert.deepEqual(await apply({ ...first, payload: reminder({ title: "Reused ID with different body" }) }), accepted);
  const current = await snapshot(first.household);
  assert.equal(current.revision, 2);
  assert.equal(current.records[0].payload.title, "New title");
});

test("simultaneous same-record CAS edits accept one and preserve a stable conflict receipt", async () => {
  const first = command();
  await apply(first);
  const edits = ["Phone one", "Phone two"].map(title => command({ household: first.household, recordId: first.recordId, baseRevision: 1, payload: reminder({ title }) }));
  const results = await Promise.all(edits.map(apply));
  assert.deepEqual(results.map(r => r.status).sort(), ["accepted", "conflict"]);
  const conflictIndex = results.findIndex(r => r.status === "conflict");
  const winner = results.find(r => r.status === "accepted");
  assert.deepEqual(results[conflictIndex].record, winner.record);
  await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 2, payload: reminder({ title: "Later" }) }));
  assert.deepEqual(await apply(edits[conflictIndex]), results[conflictIndex]);
  assert.equal((await snapshot(first.household)).revision, 3);
});

test("different records have independent revisions and household IDs isolate command receipts", async () => {
  const first = command();
  await apply(first);
  const second = await apply(command({ household: first.household }));
  assert.equal(second.revision, 2);
  assert.equal(second.record.revision, 1);
  const differentHousehold = await apply({ ...first, household: `other-${crypto.randomUUID()}` });
  assert.equal(differentHousehold.status, "accepted");
  assert.equal(differentHousehold.revision, 1);
});

test("delete retains a tombstone, is idempotent, and neither create nor CAS can resurrect", async () => {
  const first = command();
  await apply(first);
  const deletion = command({ household: first.household, recordId: first.recordId, baseRevision: 1, kind: "delete", payload: undefined });
  const deleted = await apply(deletion);
  assert.equal(deleted.status, "accepted");
  assert.equal(deleted.record.deleted, true);
  assert.equal(deleted.record.revision, 2);
  assert.deepEqual(await apply(deletion), deleted);
  for (const baseRevision of [null, 1, 2]) {
    const result = await apply(command({ household: first.household, recordId: first.recordId, baseRevision }));
    assert.equal(result.status, "conflict");
    assert.deepEqual(result.record, deleted.record);
  }
  assert.equal((await snapshot(first.household)).revision, 2);
  assert.equal((await snapshot(first.household)).records[0].deleted, true);
});

test("missing records, reused IDs and record-kind changes cannot overwrite data", async () => {
  const first = command();
  assert.equal((await apply({ ...first, baseRevision: 1 })).status, "conflict");
  assert.equal((await snapshot(first.household)).revision, 0);
  const created = await apply({ ...first, id: crypto.randomUUID() });
  assert.equal(created.status, "accepted");
  assert.equal((await apply({ ...first, id: crypto.randomUUID() })).status, "conflict");
  const changedKind = await apply(command({ household: first.household, recordId: first.recordId, baseRevision: 1,
    recordKind: "leaveBooking", payload: booking() }));
  assert.equal(changedKind.status, "conflict");
  assert.equal(changedKind.record.kind, "reminder");
});

test("payload validation rejects invalid dates, ranges, types, people and quantities atomically", async () => {
  const invalid = [
    ["reminder", reminder({ dueDate: "2026-02-29" })],
    ["reminder", reminder({ dueDate: "2026-04-31" })],
    ["reminder", reminder({ completed: "false" })],
    ["reminder", reminder({ priority: "urgent" })],
    ["reminder", reminder({ person: "someone" })],
    ["reminder", reminder({ title: " " })],
    ["reminder", reminder({ title: "a".repeat(241) })],
    ["reminder", { title: "Missing fields" }],
    ["leaveBooking", booking({ endDate: "2026-12-06" })],
    ["leaveBooking", booking({ startDate: "2026-01-01", endDate: "2027-01-02" })],
    ["leaveBooking", booking({ halfDay: true })],
    ["leaveBooking", booking({ people: ["zac", "zac"] })],
    ["leaveBooking", booking({ people: [] })],
    ["leaveBooking", booking({ startDate: null })],
    ["leaveBooking", booking({ reservedDays: 2 })],
    ["leaveBooking", booking({ startDate: null, endDate: null, reservedDays: 0, reservedYearStart: "2026-09-01" })],
    ["leaveBooking", booking({ startDate: null, endDate: null, reservedDays: 0.25, reservedYearStart: "2026-09-01" })],
    ["leaveSettings", settings({ annualDays: -1 })],
    ["leaveSettings", settings({ annualDays: 366.5 })],
    ["leaveSettings", settings({ annualDays: "30" })],
    ["leaveSettings", settings({ yearStartMonth: 123 })],
    ["leaveSettings", settings({ yearStartMonth: 2, yearStartDay: 29 })],
    ["leaveSettings", settings({ yearStartDay: 1.5 })],
    ["leaveSettings", settings({ workdays: [1, 1] })],
    ["leaveSettings", settings({ workdays: [0] })],
    ["leaveSettings", settings({ bankHolidayRegion: "uk" })],
    ["leaveSettings", settings({ openingBalances: [{ asOf: "2026-10-25", days: 12, estimated: "yes" }] })],
    ["leaveSettings", settings({ allowanceOverrides: [{ yearStart: "2026-01-01", days: 28, estimated: true }] })]
  ];
  for (const [recordKind, payload] of invalid) {
    const c = command({ recordKind, recordId: recordKind === "leaveSettings" ? "settings-zac" : crypto.randomUUID(), payload });
    await assert.rejects(apply(c), /Invalid planning details/, JSON.stringify(payload));
    assert.equal((await snapshot(c.household)).revision, 0);
    assert.equal((await snapshot(c.household)).records.length, 0);
  }
  await assert.rejects(apply(command({ recordKind: "leaveSettings", payload: settings() })), /Invalid planning details/);
});

test("valid leap dates, half days, undated reservations and estimated balances round-trip", async () => {
  const inputs = [
    command({ payload: reminder({ dueDate: "2028-02-29" }) }),
    command({ recordKind: "leaveBooking", payload: booking({ endDate: "2026-12-07", halfDay: true }) }),
    command({ recordKind: "leaveBooking", payload: booking({ startDate: null, endDate: null, reservedDays: 1, reservedYearStart: "2026-09-01" }) }),
    command({ recordKind: "leaveSettings", recordId: "settings-zac", payload: settings({ annualDays: 30.5,
      allowanceOverrides: [{ yearStart: "2026-09-01", days: 28, estimated: true }],
      openingBalances: [{ asOf: "2026-10-25", days: 12, estimated: true }] }) })
  ];
  for (const c of inputs) assert.deepEqual((await apply(c)).record.payload, c.payload);
});

test("optional booked-day adjustments and allowance notes preserve legacy settings", async () => {
  // Synthetic balances only: do not put private user records into these tests.
  const legacy = settings({ annualDays: 24,
    allowanceOverrides: [{ yearStart: "2027-09-01", days: 26, estimated: false }],
    openingBalances: [{ asOf: "2026-11-01", days: 5, estimated: false }] });
  const legacyResult = await apply(command({ recordKind: "leaveSettings", recordId: "settings-zac", payload: legacy }));
  assert.equal(legacyResult.status, "accepted");
  assert.deepEqual(legacyResult.record.payload, legacy);
  assert.equal(legacyResult.record.payload.openingBalances[0].bookedDaysIncluded ?? 0, 0);
  for (const bookedDaysIncluded of [0, 0.5, 2, 366]) {
    const payload = settings({
      allowanceOverrides: [{ yearStart: "2027-09-01", days: 26, estimated: false, note: "Includes 2 days carried over" }],
      openingBalances: [{ asOf: "2026-11-01", days: 5, estimated: false, bookedDaysIncluded }] });
    const accepted = await apply(command({ recordKind: "leaveSettings", recordId: "settings-zac", payload }));
    assert.equal(accepted.status, "accepted");
    assert.deepEqual(accepted.record.payload, payload);
  }
  for (const note of ["", "x".repeat(240)]) {
    const payload = settings({ allowanceOverrides: [{ yearStart: "2027-09-01", days: 26, estimated: false, note }] });
    assert.equal((await apply(command({ recordKind: "leaveSettings", recordId: "settings-zac", payload }))).status, "accepted");
  }
});

test("optional booked-day adjustments and notes reject invalid values atomically", async () => {
  for (const bookedDaysIncluded of [-0.5, 0.25, 366.5, 1e100, "2", true, null, {}, []]) {
    const c = command({ recordKind: "leaveSettings", recordId: "settings-zac",
      payload: settings({ openingBalances: [{ asOf: "2026-11-01", days: 5, estimated: false, bookedDaysIncluded }] }) });
    await assert.rejects(apply(c), /Invalid planning details/);
    assert.equal((await snapshot(c.household)).revision, 0);
  }
  for (const note of ["x".repeat(241), 2, true, null, {}, []]) {
    const c = command({ recordKind: "leaveSettings", recordId: "settings-zac",
      payload: settings({ allowanceOverrides: [{ yearStart: "2027-09-01", days: 26, estimated: false, note }] }) });
    await assert.rejects(apply(c), /Invalid planning details/);
    assert.equal((await snapshot(c.household)).revision, 0);
  }
});

test("seed reruns preserve edits and tombstones and only advance revision for inserts", async () => {
  await db.exec(await readFile(seed, "utf8"));
  const initial = await snapshot("az-cupboard");
  assert.equal(initial.revision, 6);
  assert.equal(initial.records.length, 6);
  const zac = initial.records.find(r => r.id === "settings-zac");
  const adiba = initial.records.find(r => r.id === "settings-adiba");
  assert.equal(zac.payload.annualDays, 30);
  assert.equal(zac.payload.employer, "Example employer");
  assert.equal(adiba.payload.employer, "Example employer");
  assert.deepEqual(zac.payload.allowanceOverrides, [{ yearStart: "2026-09-01", days: 28, estimated: true }]);
  assert.equal(adiba.payload.annualDays, 26);
  assert.deepEqual(adiba.payload.openingBalances, [{ asOf: "2026-10-25", days: 6, estimated: false, bookedDaysIncluded: 5 }]);
  assert.deepEqual(adiba.payload.allowanceOverrides, [{ yearStart: "2027-01-01", days: 29,
    estimated: false, note: "Includes 3 days carried over" }]);
  const reservedDay = initial.records.find(r => r.id === "booking-reserved-day");
  assert.deepEqual(reservedDay.payload.people, ["zac"]);
  assert.equal(reservedDay.payload.title, "Reserved day");
  assert.equal(reservedDay.payload.reservedDays, 1);
  assert.equal(reservedDay.payload.reservedYearStart, "2026-09-01");
  await apply(command({ household: "az-cupboard", recordId: zac.id, recordKind: zac.kind, baseRevision: 1,
    payload: { ...zac.payload, annualDays: 31 } }));
  await apply(command({ household: "az-cupboard", recordId: reservedDay.id, recordKind: reservedDay.kind, baseRevision: 1, kind: "delete" }));
  const edited = await snapshot("az-cupboard");
  await db.exec(await readFile(seed, "utf8"));
  const rerun = await snapshot("az-cupboard");
  assert.equal(rerun.revision, 8);
  assert.deepEqual(rerun.records, edited.records);
  await db.exec("SET cupboard.household_id = 'alternate-seed-household'");
  await db.exec(await readFile(seed, "utf8"));
  assert.equal((await snapshot("alternate-seed-household")).records.length, 6);
  await db.exec("RESET cupboard.household_id");
});

test("planning writes do not touch cupboard households, items, meals or command logs", async () => {
  await db.exec("INSERT INTO cupboard_households(id,revision) VALUES('unchanged-cupboard',17)");
  await db.exec("INSERT INTO cupboard_items(household_id,id,name,quantity_milliunits,low_level_milliunits,category,revision) VALUES('unchanged-cupboard','pasta','Pasta',1000,1000,'Food',3)");
  await db.exec("INSERT INTO cupboard_meals(household_id,day_key,meal_kind,title,audience,revision) VALUES('unchanged-cupboard','2026-12-07','dinner','Pasta','both',2)");
  const tables = ["cupboard_households", "cupboard_items", "cupboard_meals", "cupboard_commands", "cupboard_meal_commands"];
  const before = await Promise.all(tables.map(table => db.query(`SELECT to_jsonb(t) AS row FROM ${table} t`)));
  const c = command({ household: "unchanged-cupboard" });
  await apply(c);
  await apply(command({ household: c.household, recordId: c.recordId, baseRevision: 1, kind: "delete" }));
  const after = await Promise.all(tables.map(table => db.query(`SELECT to_jsonb(t) AS row FROM ${table} t`)));
  assert.deepEqual(after.map(r => r.rows), before.map(r => r.rows));
});

function response() {
  return { code: 200, headers: {}, body: null,
    status(value) { this.code = value; return this; },
    setHeader(name, value) { this.headers[name] = value; return this; },
    send(body) { this.body = JSON.parse(body); return this; }, end() { return this; } };
}

test("API envelope rejects malformed commands before any database access", async () => {
  assert.equal(validPlanningCommand(command()), true);
  for (const changes of [{ id: "not-uuid" }, { recordId: 123 }, { deviceName: " " }, { kind: "other" },
    { recordKind: "other" }, { baseRevision: -1 }, { baseRevision: 1.5 }, { kind: "delete" },
    { createdAt: "yesterday" }, { payload: [] }, { payload: { title: "a".repeat(32769) } }]) {
    const c = command(changes);
    assert.equal(validPlanningCommand(c), false, JSON.stringify(changes));
    const res = response();
    await commandHandler({ method: "POST", headers: {}, body: c }, res);
    assert.equal(res.code, 400);
  }
});

test("planning API has cache/CORS safeguards and explicit method handling", async () => {
  for (const handler of [planningHandler, commandHandler]) {
    const options = response();
    await handler({ method: "OPTIONS", headers: { origin: "https://cupboard-list-site.vercel.app" } }, options);
    assert.equal(options.code, 204);
    assert.equal(options.headers["access-control-allow-origin"], "https://cupboard-list-site.vercel.app");
    assert.match(options.headers["cache-control"], /no-store/);
    const wrong = response();
    await handler({ method: "PATCH", headers: {} }, wrong);
    assert.equal(wrong.code, 405);
  }
});

test("real API handlers execute against isolated Postgres with correct status and receipt semantics", async () => {
  const priorUrl = process.env.DATABASE_URL;
  const priorFetch = neonConfig.fetchFunction;
  process.env.DATABASE_URL = "postgresql://planning_test:local@planning-test.invalid/planning_test";
  let calls = 0;
  // Exercise the real tagged SQL + driver decoding without any network access.
  neonConfig.fetchFunction = async (_url, options) => {
    calls += 1;
    const { query, params } = JSON.parse(options.body);
    try {
      const result = await db.query(query, params);
      const names = Object.keys(result.rows[0]);
      return new Response(JSON.stringify({ fields: names.map(name => ({ name, dataTypeID: 3802 })),
        rows: result.rows.map(row => names.map(name => JSON.stringify(row[name]))), rowCount: result.rows.length }));
    } catch (error) {
      return new Response(JSON.stringify({ code: error.code, message: error.message }), { status: 400 });
    }
  };
  try {
    const c = command({ payload: reminder({ shared: true }) });
    const accepted = response();
    await commandHandler({ method: "POST", headers: {}, body: JSON.stringify(c) }, accepted);
    assert.equal(accepted.code, 200);
    assert.equal(accepted.body.status, "accepted");
    assert.equal(accepted.body.record.payload.shared, true);
    const conflictCommand = { ...c, id: crypto.randomUUID() };
    const conflict = response();
    await commandHandler({ method: "POST", headers: {}, body: conflictCommand }, conflict);
    assert.equal(conflict.code, 409);
    assert.equal(conflict.body.status, "conflict");
    assert.deepEqual(conflict.body.record, accepted.body.record);
    const retried = response();
    await commandHandler({ method: "POST", headers: {}, body: conflictCommand }, retried);
    assert.equal(retried.code, 409);
    assert.deepEqual(retried.body, conflict.body);
    const read = response();
    await planningHandler({ method: "GET", headers: {} }, read);
    assert.equal(read.code, 200);
    assert.equal(read.body.records.find(record => record.id === c.recordId).payload.shared, true);
    assert.ok(Number.isInteger(read.body.revision));
    const invalid = response();
    await commandHandler({ method: "POST", headers: {}, body: command({ payload: reminder({ dueDate: "2026-02-30" }) }) }, invalid);
    assert.equal(invalid.code, 400);
    assert.match(invalid.body.error, /Invalid planning command/);
    assert.equal(calls, 5);
    neonConfig.fetchFunction = async () => { throw new Error("Private database diagnostics must not leak"); };
    const unavailable = response();
    await planningHandler({ method: "GET", headers: {} }, unavailable);
    assert.equal(unavailable.code, 503);
    assert.equal(unavailable.body.error, "The shared planning database is temporarily unavailable.");
  } finally {
    neonConfig.fetchFunction = priorFetch;
    if (priorUrl === undefined) delete process.env.DATABASE_URL;
    else process.env.DATABASE_URL = priorUrl;
  }
});

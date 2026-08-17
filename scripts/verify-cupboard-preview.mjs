import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";

const rawBaseUrl = process.env.CUPBOARD_PREVIEW_URL;
if (!rawBaseUrl) {
  throw new Error("CUPBOARD_PREVIEW_URL is required.");
}

const baseUrl = new URL(rawBaseUrl);
const productionHostname = "cupboard-list-site.vercel.app";
if (
  baseUrl.protocol !== "https:" ||
  baseUrl.hostname === productionHostname ||
  !baseUrl.hostname.startsWith("cupboard-list-site-") ||
  !baseUrl.hostname.endsWith(".vercel.app")
) {
  throw new Error("Refusing to mutate anything except a Cupboard Vercel Preview deployment.");
}

const commandUrl = new URL("/api/v2/cupboard-command", baseUrl);
const snapshotUrl = new URL("/api/v2/cupboard", baseUrl);
const activityUrl = new URL("/api/v2/cupboard-activity?limit=200", baseUrl);
const runId = randomUUID();
const itemId = `e2e-item-${runId}`;

async function jsonRequest(url, options = {}) {
  const response = await fetch(url, options);
  const text = await response.text();
  const payload = text ? JSON.parse(text) : null;
  return { response, payload };
}

function fixtureCommand(overrides) {
  return {
    id: randomUUID(),
    deviceId: "e2e-device-a",
    deviceName: "Preview iPhone A",
    itemId,
    createdAt: new Date().toISOString(),
    ...overrides
  };
}

async function sendCommand(command) {
  return jsonRequest(commandUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(command)
  });
}

async function snapshot() {
  const result = await jsonRequest(snapshotUrl);
  assert.equal(result.response.status, 200);
  return result.payload;
}

const initial = await snapshot();
assert.deepEqual(initial.items, [], "Preview database must be empty before mutation tests.");
assert.equal(initial.householdRevision, 0);

const createCommand = fixtureCommand({
  id: randomUUID(),
  kind: "createItem",
  payload: {
    item: {
      id: itemId,
      name: "Preview lentils",
      quantityMilliunits: 1000,
      lowLevelMilliunits: 2000,
      category: "Fixtures",
      revision: 0,
      deletedAt: null,
      updatedAt: new Date().toISOString()
    }
  }
});
const firstCreate = await sendCommand(createCommand);
const retriedCreate = await sendCommand(createCommand);
assert.equal(firstCreate.response.status, 200);
assert.equal(firstCreate.payload.status, "accepted");
assert.equal(retriedCreate.response.status, 200);
assert.equal(retriedCreate.payload.status, "duplicate");
assert.equal(retriedCreate.payload.householdRevision, firstCreate.payload.householdRevision);

const incrementA = fixtureCommand({
  kind: "adjustQuantity",
  payload: { deltaMilliunits: 1000 }
});
const incrementB = fixtureCommand({
  deviceId: "e2e-device-b",
  deviceName: "Preview iPhone B",
  kind: "adjustQuantity",
  payload: { deltaMilliunits: 1000 }
});
const incrementResults = await Promise.all([
  sendCommand(incrementA),
  sendCommand(incrementB)
]);
assert.deepEqual(incrementResults.map(({ response }) => response.status), [200, 200]);
let current = await snapshot();
let currentItem = current.items.find((item) => item.id === itemId);
assert.equal(currentItem.quantityMilliunits, 3000);

const sharedRevision = currentItem.revision;
const renameCommand = fixtureCommand({
  kind: "patchItem",
  baseItemRevision: sharedRevision,
  payload: { patch: { name: "Preview green lentils" } }
});
const quantityCommand = fixtureCommand({
  deviceId: "e2e-device-b",
  deviceName: "Preview iPhone B",
  kind: "adjustQuantity",
  payload: { deltaMilliunits: 500 }
});
const mergeResults = await Promise.all([
  sendCommand(renameCommand),
  sendCommand(quantityCommand)
]);
assert.deepEqual(mergeResults.map(({ response }) => response.status), [200, 200]);
current = await snapshot();
currentItem = current.items.find((item) => item.id === itemId);
assert.equal(currentItem.name, "Preview green lentils");
assert.equal(currentItem.quantityMilliunits, 3500);

const conflictBaseRevision = currentItem.revision;
const conflictingNameA = fixtureCommand({
  kind: "patchItem",
  baseItemRevision: conflictBaseRevision,
  payload: { patch: { name: "Phone A lentils" } }
});
const conflictingNameB = fixtureCommand({
  deviceId: "e2e-device-b",
  deviceName: "Preview iPhone B",
  kind: "patchItem",
  baseItemRevision: conflictBaseRevision,
  payload: { patch: { name: "Phone B lentils" } }
});
const conflictResults = await Promise.all([
  sendCommand(conflictingNameA),
  sendCommand(conflictingNameB)
]);
assert.deepEqual(
  conflictResults.map(({ response }) => response.status).sort(),
  [200, 409]
);
assert.equal(
  conflictResults.filter(({ payload }) => payload.status === "conflict").length,
  1
);

current = await snapshot();
currentItem = current.items.find((item) => item.id === itemId);
const revisionBeforeDelete = currentItem.revision;
const deleteCommand = fixtureCommand({
  kind: "deleteItem",
  baseItemRevision: revisionBeforeDelete,
  payload: {}
});
const deleted = await sendCommand(deleteCommand);
assert.equal(deleted.response.status, 200);
assert.ok(deleted.payload.item.deletedAt);

const staleEdit = await sendCommand(fixtureCommand({
  kind: "patchItem",
  baseItemRevision: revisionBeforeDelete,
  payload: { patch: { category: "Must not resurrect" } }
}));
assert.equal(staleEdit.response.status, 409);
assert.equal(staleEdit.payload.status, "conflict");

const restoreCommand = fixtureCommand({
  kind: "restoreItem",
  baseItemRevision: deleted.payload.item.revision,
  payload: {}
});
const restored = await sendCommand(restoreCommand);
assert.equal(restored.response.status, 200);
assert.equal(restored.payload.item.deletedAt, null);
assert.notEqual(restored.payload.item.category, "Must not resurrect");

const beforeInvalid = await snapshot();
const invalid = await sendCommand(fixtureCommand({
  kind: "unsupportedCommand",
  payload: {}
}));
assert.equal(invalid.response.status, 400);
const afterInvalid = await snapshot();
assert.equal(afterInvalid.householdRevision, beforeInvalid.householdRevision);

const cachedRead = await fetch(snapshotUrl, {
  headers: { "if-none-match": `"r${afterInvalid.householdRevision}"` }
});
assert.equal(cachedRead.status, 304);

const activityResult = await jsonRequest(activityUrl);
assert.equal(activityResult.response.status, 200);
const activity = activityResult.payload;
assert.equal(activity.filter((entry) => entry.id === createCommand.id).length, 1);
assert.equal(new Set(activity.map((entry) => entry.id)).size, activity.length);
assert.ok(activity.some((entry) => entry.status === "conflict"));
assert.ok(activity.some((entry) => entry.deviceId === "e2e-device-a"));
assert.ok(activity.some((entry) => entry.deviceId === "e2e-device-b"));

console.log(JSON.stringify({
  verified: true,
  previewHost: baseUrl.hostname,
  householdRevision: afterInvalid.householdRevision,
  activityEntries: activity.length,
  scenarios: [
    "idempotent retry",
    "two-device atomic quantity",
    "non-overlapping merge",
    "same-field conflict",
    "tombstone and exact restore",
    "invalid-command rollback",
    "ETag cache validation",
    "auditable unique activity"
  ]
}, null, 2));

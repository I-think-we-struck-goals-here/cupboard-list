import test from "node:test";
import assert from "node:assert/strict";

import {
  LEGACY_STORAGE_KEY,
  createRecoveryPayload,
  parseLegacyBrowserState
} from "../src/recovery-core.js";

test("preserves an entire valid browser copy in a recovery payload", () => {
  const state = {
    items: [
      {
        id: "salt-id",
        name: "Salt",
        quantity: "1.25",
        lowLevel: "1",
        category: "Spices & Seasonings"
      }
    ],
    customCategories: ["Household"]
  };
  const parsed = parseLegacyBrowserState(JSON.stringify(state));
  const payload = createRecoveryPayload({
    legacyState: parsed,
    lastLocalWriteAt: "2026-08-14T20:00:00.000Z",
    origin: "https://cupboard-list-site.vercel.app",
    recoveredAt: "2026-08-15T00:00:00.000Z"
  });

  assert.deepEqual(payload.legacyState, state);
  assert.equal(payload.storageKey, LEGACY_STORAGE_KEY);
  assert.equal(payload.lastLocalWriteAt, "2026-08-14T20:00:00.000Z");
});

test("rejects missing or malformed browser copies without inventing data", () => {
  assert.throws(
    () => parseLegacyBrowserState(null),
    (error) => error.code === "NO_LEGACY_STATE"
  );
  assert.throws(() => parseLegacyBrowserState('{"items":"not-an-array"}'));
  assert.throws(() =>
    parseLegacyBrowserState('{"items":[{"id":"1","name":"Salt"}]}')
  );
});

import { readFile } from "node:fs/promises";
import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import { PGlite } from "@electric-sql/pglite";

const migrationUrl = new URL("../database/001_cupboard_sync.sql", import.meta.url);
let db;

before(async () => {
  db = new PGlite();
  await db.exec(await readFile(migrationUrl, "utf8"));
});

after(async () => {
  await db.close();
});

function command(overrides = {}) {
  const id = overrides.id || globalThis.crypto.randomUUID();
  const itemId = overrides.itemId || `item-${id}`;
  return {
    householdId: overrides.householdId || `test-${globalThis.crypto.randomUUID()}`,
    id,
    deviceId: overrides.deviceId || "test-phone-one",
    deviceName: overrides.deviceName || "Test iPhone",
    kind: overrides.kind || "createItem",
    itemId,
    baseItemRevision: overrides.baseItemRevision ?? null,
    payload:
      overrides.payload ||
      {
        item: {
          id: itemId,
          name: "Pasta",
          quantityMilliunits: 1000,
          lowLevelMilliunits: 1000,
          category: "Grains & Pasta",
          revision: 0,
          deletedAt: null,
          updatedAt: "2026-08-14T12:00:00Z"
        }
      },
    createdAt: overrides.createdAt || "2026-08-14T12:00:00Z"
  };
}

async function apply(value) {
  const result = await db.query(
    `SELECT cupboard_apply_command(
      $1, $2, $3, $4, $5, $6, $7, $8::jsonb, $9::timestamptz
    ) AS result`,
    [
      value.householdId,
      value.id,
      value.deviceId,
      value.deviceName,
      value.kind,
      value.itemId,
      value.baseItemRevision,
      JSON.stringify(value.payload),
      value.createdAt
    ]
  );
  return result.rows[0].result;
}

async function storedItem(householdId, itemId) {
  const result = await db.query(
    `SELECT cupboard_item_to_json(i) AS item
     FROM cupboard_items i
     WHERE household_id = $1 AND id = $2`,
    [householdId, itemId]
  );
  return result.rows[0]?.item;
}

function mealCommand(overrides = {}) {
  return {
    householdId: overrides.householdId || `meal-test-${globalThis.crypto.randomUUID()}`,
    id: overrides.id || globalThis.crypto.randomUUID(),
    deviceId: overrides.deviceId || "test-phone-one",
    deviceName: overrides.deviceName || "Test iPhone",
    kind: overrides.kind || "setMeal",
    dayKey: overrides.dayKey || "2026-08-17",
    mealKind: overrides.mealKind || "dinner",
    baseMealRevision: overrides.baseMealRevision ?? null,
    title: overrides.title ?? "Miso chicken",
    audience: overrides.audience ?? "both",
    recipeURL: overrides.recipeURL ?? null,
    createdAt: overrides.createdAt || "2026-08-17T12:00:00Z"
  };
}

async function applyMeal(value) {
  const result = await db.query(
    `SELECT cupboard_apply_meal_command(
      $1, $2, $3, $4, $5, $6::date, $7, $8, $9, $10, $11, $12::timestamptz
    ) AS result`,
    [value.householdId, value.id, value.deviceId, value.deviceName, value.kind,
      value.dayKey, value.mealKind, value.baseMealRevision, value.title,
      value.audience, value.recipeURL, value.createdAt]
  );
  return result.rows[0].result;
}

test("meal retries apply once and stale same-slot edits conflict", async () => {
  const first = mealCommand({
    id: "stable-meal-command",
    recipeURL: "https://example.com/miso-chicken"
  });
  const accepted = await applyMeal(first);
  assert.equal(accepted.status, "accepted");
  assert.equal(accepted.meal.recipeUrl, "https://example.com/miso-chicken");
  assert.equal((await applyMeal(first)).status, "duplicate");

  const changed = await applyMeal(mealCommand({
    householdId: first.householdId,
    baseMealRevision: 1,
    title: "Fresh pesto pasta",
    recipeURL: "https://example.com/pesto"
  }));
  assert.equal(changed.status, "accepted");
  assert.equal(changed.meal.recipeUrl, "https://example.com/pesto");

  const stale = await applyMeal(mealCommand({
    householdId: first.householdId,
    deviceId: "test-phone-two",
    baseMealRevision: 1,
    title: "Pizza"
  }));
  assert.equal(stale.status, "conflict");
  assert.equal(stale.conflict.currentMeal.title, "Fresh pesto pasta");
  assert.equal(stale.conflict.currentMeal.recipeUrl, "https://example.com/pesto");
});

test("lunch and dinner are independent and clearing leaves a tombstone", async () => {
  const lunch = mealCommand({ mealKind: "lunch", title: "Salad", audience: "zac" });
  await applyMeal(lunch);
  const dinner = await applyMeal(mealCommand({
    householdId: lunch.householdId,
    mealKind: "dinner",
    title: "Pizza"
  }));
  assert.equal(dinner.status, "accepted");

  const cleared = await applyMeal(mealCommand({
    householdId: lunch.householdId,
    kind: "clearMeal",
    mealKind: "lunch",
    baseMealRevision: 1,
    title: null,
    audience: null
  }));
  assert.equal(cleared.status, "accepted");
  assert.ok(cleared.meal.deletedAt);
  assert.equal(cleared.meal.revision, 2);
});

test("meal recipe links are optional and invalid schemes are rejected", async () => {
  const withoutLink = await applyMeal(mealCommand());
  assert.equal(withoutLink.status, "accepted");
  assert.equal(withoutLink.meal.recipeUrl, null);

  const invalid = mealCommand({ recipeURL: "javascript:alert(1)" });
  await assert.rejects(applyMeal(invalid), /Meal details are invalid/);
  const stored = await db.query(
    "SELECT count(*)::int AS count FROM cupboard_meal_commands WHERE household_id = $1",
    [invalid.householdId]
  );
  assert.equal(stored.rows[0].count, 0);
});

test("a retried command ID applies its quantity change exactly once", async () => {
  const create = command();
  assert.equal((await apply(create)).status, "accepted");

  const adjustment = command({
    householdId: create.householdId,
    id: "stable-adjust-command",
    itemId: create.itemId,
    kind: "adjustQuantity",
    payload: { deltaMilliunits: 1000 }
  });
  assert.equal((await apply(adjustment)).status, "accepted");
  assert.equal((await apply(adjustment)).status, "duplicate");

  const item = await storedItem(create.householdId, create.itemId);
  assert.equal(item.quantityMilliunits, 2000);
  assert.equal(item.revision, 2);
});

test("two iPhones increasing the same item both take effect", async () => {
  const create = command();
  await apply(create);

  const first = command({
    householdId: create.householdId,
    id: "phone-one-adjust",
    itemId: create.itemId,
    kind: "adjustQuantity",
    payload: { deltaMilliunits: 1000 }
  });
  const second = command({
    householdId: create.householdId,
    id: "phone-two-adjust",
    deviceId: "test-phone-two",
    itemId: create.itemId,
    kind: "adjustQuantity",
    payload: { deltaMilliunits: 1000 }
  });

  const [firstResult, secondResult] = await Promise.all([apply(first), apply(second)]);
  assert.equal(firstResult.status, "accepted");
  assert.equal(secondResult.status, "accepted");
  assert.equal((await storedItem(create.householdId, create.itemId)).quantityMilliunits, 3000);
});

test("a name edit and a quantity adjustment preserve both fields", async () => {
  const create = command();
  await apply(create);
  await apply(
    command({
      householdId: create.householdId,
      itemId: create.itemId,
      kind: "adjustQuantity",
      payload: { deltaMilliunits: 1000 }
    })
  );

  const rename = await apply(
    command({
      householdId: create.householdId,
      itemId: create.itemId,
      kind: "patchItem",
      baseItemRevision: 1,
      payload: { patch: { name: "Spaghetti" } }
    })
  );
  const item = await storedItem(create.householdId, create.itemId);

  assert.equal(rename.status, "accepted");
  assert.equal(item.name, "Spaghetti");
  assert.equal(item.quantityMilliunits, 2000);
});

test("overlapping stale edits return a conflict instead of overwriting", async () => {
  const create = command();
  await apply(create);
  const first = await apply(
    command({
      householdId: create.householdId,
      itemId: create.itemId,
      kind: "patchItem",
      baseItemRevision: 1,
      payload: { patch: { name: "Spaghetti" } }
    })
  );
  const second = await apply(
    command({
      householdId: create.householdId,
      deviceId: "test-phone-two",
      itemId: create.itemId,
      kind: "patchItem",
      baseItemRevision: 1,
      payload: { patch: { name: "Linguine" } }
    })
  );

  assert.equal(first.status, "accepted");
  assert.equal(second.status, "conflict");
  assert.equal(second.conflict.currentItem.name, "Spaghetti");
  assert.equal((await storedItem(create.householdId, create.itemId)).name, "Spaghetti");
});

test("a tombstone blocks stale edits and only an exact restore revives it", async () => {
  const create = command();
  await apply(create);
  const deletion = await apply(
    command({
      householdId: create.householdId,
      itemId: create.itemId,
      kind: "deleteItem",
      baseItemRevision: 1,
      payload: {}
    })
  );
  const staleEdit = await apply(
    command({
      householdId: create.householdId,
      itemId: create.itemId,
      kind: "patchItem",
      baseItemRevision: 1,
      payload: { patch: { name: "Resurrected" } }
    })
  );

  assert.equal(deletion.status, "accepted");
  assert.equal(staleEdit.status, "conflict");
  assert.ok((await storedItem(create.householdId, create.itemId)).deletedAt);

  const restore = await apply(
    command({
      householdId: create.householdId,
      itemId: create.itemId,
      kind: "restoreItem",
      baseItemRevision: 2,
      payload: {}
    })
  );
  assert.equal(restore.status, "accepted");
  assert.equal((await storedItem(create.householdId, create.itemId)).deletedAt, null);
});

test("invalid commands roll back cleanly and cannot poison later reads", async () => {
  const create = command();
  await apply(create);
  const invalid = command({
    householdId: create.householdId,
    itemId: create.itemId,
    kind: "adjustQuantity",
    payload: { deltaMilliunits: "not-a-number" }
  });

  await assert.rejects(apply(invalid), /Quantity adjustment must be an integer/);
  const count = await db.query(
    "SELECT count(*)::int AS count FROM cupboard_commands WHERE household_id = $1",
    [create.householdId]
  );
  assert.equal(count.rows[0].count, 1);
  assert.equal((await storedItem(create.householdId, create.itemId)).quantityMilliunits, 1000);
});

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { PGlite } from "@electric-sql/pglite";
import { canonicalItemsHash } from "../scripts/cupboard-migration-core.mjs";
import {
  buildRecoveryCommands,
  buildRecoveryPlan,
  normaliseRecoverySource
} from "../scripts/cupboard-recovery-plan-core.mjs";

const migrationUrl = new URL("../database/001_cupboard_sync.sql", import.meta.url);

function legacyItem(id, name, quantity, category = "Other") {
  return { id, name, quantity, lowLevel: "1", category };
}

test("the full recovery command plan applies and retries exactly once in Postgres", async () => {
  const db = new PGlite();
  try {
    await db.exec(await readFile(migrationUrl, "utf8"));
    const householdId = "recovery-e2e-household";

    async function apply(command) {
      const result = await db.query(
        `SELECT cupboard_apply_command(
          $1, $2, $3, $4, $5, $6, $7, $8::jsonb, $9::timestamptz
        ) AS result`,
        [
          householdId,
          command.id,
          command.deviceId,
          command.deviceName,
          command.kind,
          command.itemId,
          command.baseItemRevision,
          JSON.stringify(command.payload),
          command.createdAt
        ]
      );
      return result.rows[0].result;
    }

    function create(id, name, quantityMilliunits) {
      return {
        id: `seed-create-${id}`,
        deviceId: "seed",
        deviceName: "Recovery test seed",
        kind: "createItem",
        itemId: id,
        baseItemRevision: null,
        payload: {
          item: {
            id,
            name,
            quantityMilliunits,
            lowLevelMilliunits: 1000,
            category: "Other",
            revision: 0,
            deletedAt: null,
            updatedAt: null
          }
        },
        createdAt: "2026-08-15T00:00:00.000Z"
      };
    }

    await apply(create("live-pasta", "Pasta", 2000));
    await apply(create("live-salt", "Salt", 1000));
    await apply(create("live-paper", "Paper towels", 1000));
    await apply({
      id: "seed-delete-salt",
      deviceId: "seed",
      deviceName: "Recovery test seed",
      kind: "deleteItem",
      itemId: "live-salt",
      baseItemRevision: 1,
      payload: {},
      createdAt: "2026-08-15T00:01:00.000Z"
    });

    const browser = normaliseRecoverySource("Adiba browser", {
      source: "legacy-browser-local-storage",
      recoveredAt: "2026-08-15T01:00:00.000Z",
      lastLocalWriteAt: "2026-08-14T23:00:00.000Z",
      legacyState: {
        items: [
          legacyItem("browser-pasta", "Pasta", "3"),
          legacyItem("browser-salt", "Salt", "2"),
          legacyItem("browser-oats", "Oats", "1")
        ]
      }
    });
    const fallback = normaliseRecoverySource("Retained backup", {
      data: { items: [legacyItem("old-kitchen-roll", "Kitchen roll", "4", "Home")] }
    });
    const plan = buildRecoveryPlan([browser, fallback]);

    const currentResult = await db.query(
      `SELECT id, name, quantity_milliunits, low_level_milliunits,
              category, revision, deleted_at
       FROM cupboard_items
       WHERE household_id = $1
       ORDER BY id`,
      [householdId]
    );
    const currentItems = currentResult.rows.map((row) => ({
      id: row.id,
      name: row.name,
      quantityMilliunits: Number(row.quantity_milliunits),
      lowLevelMilliunits: Number(row.low_level_milliunits),
      category: row.category,
      revision: Number(row.revision),
      deletedAt: row.deleted_at
    }));
    const commandPlan = buildRecoveryCommands({
      plan,
      currentItems,
      recoveryId: "postgres-e2e"
    });

    const firstResults = [];
    for (const command of commandPlan.commands) firstResults.push(await apply(command));
    assert.ok(firstResults.every((result) => result.status === "accepted"));

    const firstFinal = await db.query(
      `SELECT id, name, quantity_milliunits, low_level_milliunits, category
       FROM cupboard_items
       WHERE household_id = $1 AND deleted_at IS NULL
       ORDER BY id`,
      [householdId]
    );
    const finalItems = firstFinal.rows.map((row) => ({
      id: row.id,
      name: row.name,
      quantityMilliunits: Number(row.quantity_milliunits),
      lowLevelMilliunits: Number(row.low_level_milliunits),
      category: row.category
    }));
    assert.equal(finalItems.length, commandPlan.expectedItemCount);
    assert.equal(canonicalItemsHash(finalItems), commandPlan.expectedCanonicalHash);
    assert.equal(finalItems.find((item) => item.name === "Pasta").quantityMilliunits, 3000);
    assert.equal(finalItems.find((item) => item.name === "Salt").quantityMilliunits, 2000);
    assert.ok(finalItems.some((item) => item.name === "Paper towels"));
    assert.ok(finalItems.some((item) => item.name === "Kitchen roll"));

    const retryResults = [];
    for (const command of commandPlan.commands) retryResults.push(await apply(command));
    assert.ok(retryResults.every((result) => result.status === "duplicate"));

    const afterRetry = await db.query(
      `SELECT id, name, quantity_milliunits, low_level_milliunits, category
       FROM cupboard_items
       WHERE household_id = $1 AND deleted_at IS NULL
       ORDER BY id`,
      [householdId]
    );
    const afterRetryItems = afterRetry.rows.map((row) => ({
      id: row.id,
      name: row.name,
      quantityMilliunits: Number(row.quantity_milliunits),
      lowLevelMilliunits: Number(row.low_level_milliunits),
      category: row.category
    }));
    assert.equal(canonicalItemsHash(afterRetryItems), commandPlan.expectedCanonicalHash);
  } finally {
    await db.close();
  }
});

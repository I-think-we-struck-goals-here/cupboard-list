import { isAbsolute, basename } from "node:path";
import { readFile, writeFile } from "node:fs/promises";
import process from "node:process";
import { neon } from "@neondatabase/serverless";
import { canonicalItemsHash } from "./cupboard-migration-core.mjs";
import {
  buildRecoveryCommands,
  buildRecoveryPlan,
  normaliseRecoverySource
} from "./cupboard-recovery-plan-core.mjs";

const argumentsSet = new Set(process.argv.slice(2));
const applyChanges = argumentsSet.has("--apply");
const sourcePaths = process.argv.slice(2).filter((argument) => !argument.startsWith("--"));
if (sourcePaths.length < 2) {
  throw new Error(
    "Usage: node scripts/apply-cupboard-recovery.mjs <freshest.json> <next.json> [older.json ...] [--apply]"
  );
}

const sources = [];
for (const path of sourcePaths) {
  const value = JSON.parse(await readFile(path, "utf8"));
  sources.push(normaliseRecoverySource(basename(path), value));
}
const plan = buildRecoveryPlan(sources);
console.log(
  `Recovery plan: ${plan.candidateItemCount} logical items, ` +
  `${plan.missingFromPrimary.length} absent from the primary source, ` +
  `${plan.differingItems.length} field differences, ` +
  `${plan.nameCollisions.length} name collisions, ` +
  `canonical SHA-256 ${plan.candidateCanonicalHash}.`
);

if (plan.nameCollisions.length) {
  throw new Error("Resolve every recovery-plan name collision before applying changes.");
}
if (!applyChanges) {
  console.log("No database writes were made. Add --apply only after reviewing this exact plan hash.");
  process.exit(0);
}

const databaseUrl = process.env.DATABASE_URL;
const recoveryApiUrl = process.env.CUPBOARD_RECOVERY_API_URL?.replace(/\/$/, "");
const householdId = process.env.CUPBOARD_HOUSEHOLD_ID || "az-cupboard";
const recoveryId = process.env.CUPBOARD_RECOVERY_ID;
const approvedHash = process.env.CUPBOARD_RECOVERY_APPROVED_HASH;
const backupPath = process.env.CUPBOARD_RECOVERY_BACKUP_PATH;
if (!databaseUrl && !recoveryApiUrl) {
  throw new Error("DATABASE_URL or CUPBOARD_RECOVERY_API_URL is required for --apply.");
}
if (approvedHash !== plan.candidateCanonicalHash) {
  throw new Error("CUPBOARD_RECOVERY_APPROVED_HASH does not match the reviewed plan.");
}
if (!/^[a-zA-Z0-9._-]{4,80}$/.test(recoveryId ?? "")) {
  throw new Error("Set CUPBOARD_RECOVERY_ID to a stable cutover identifier.");
}
if (!backupPath || !isAbsolute(backupPath)) {
  throw new Error("Set CUPBOARD_RECOVERY_BACKUP_PATH to a new absolute JSON path.");
}

const sql = databaseUrl ? neon(databaseUrl) : null;
let latestApiSnapshot = null;

async function fetchItems({ activeOnly = false } = {}) {
  if (recoveryApiUrl) {
    const response = await fetch(`${recoveryApiUrl}/api/v2/cupboard`, {
      headers: { accept: "application/json" },
      signal: AbortSignal.timeout(20_000)
    });
    if (!response.ok) {
      throw new Error(`Recovery snapshot request failed with HTTP ${response.status}.`);
    }
    const snapshot = await response.json();
    if (!snapshot || !Array.isArray(snapshot.items)) {
      throw new Error("Recovery snapshot response is invalid.");
    }
    latestApiSnapshot = snapshot;
    return snapshot.items
      .filter((item) => !activeOnly || item.deletedAt === null)
      .map((item) => ({
        id: item.id,
        name: item.name,
        quantityMilliunits: Number(item.quantityMilliunits),
        lowLevelMilliunits: Number(item.lowLevelMilliunits),
        category: item.category,
        revision: Number(item.revision),
        deletedAt: item.deletedAt,
        updatedAt: item.updatedAt
      }));
  }

  const rows = activeOnly
    ? await sql`
        SELECT id, name, quantity_milliunits, low_level_milliunits,
               category, revision, deleted_at, updated_at
        FROM cupboard_items
        WHERE household_id = ${householdId} AND deleted_at IS NULL
        ORDER BY id
      `
    : await sql`
        SELECT id, name, quantity_milliunits, low_level_milliunits,
               category, revision, deleted_at, updated_at
        FROM cupboard_items
        WHERE household_id = ${householdId}
        ORDER BY id
      `;
  return rows.map((row) => ({
    id: row.id,
    name: row.name,
    quantityMilliunits: Number(row.quantity_milliunits),
    lowLevelMilliunits: Number(row.low_level_milliunits),
    category: row.category,
    revision: Number(row.revision),
    deletedAt: row.deleted_at,
    updatedAt: row.updated_at
  }));
}

const currentItems = await fetchItems();
const commandPlan = buildRecoveryCommands({ plan, currentItems, recoveryId });
const backup = {
  schemaVersion: 1,
  source: "cupboard-v2-pre-recovery",
  householdId,
  recoveryId,
  createdAt: new Date().toISOString(),
  householdRevision: latestApiSnapshot?.householdRevision ?? null,
  itemCount: currentItems.length,
  items: currentItems
};
await writeFile(backupPath, `${JSON.stringify(backup, null, 2)}\n`, {
  encoding: "utf8",
  flag: "wx"
});
console.log(`Saved the immutable pre-recovery backup to ${backupPath}.`);
console.log(
  `Applying ${commandPlan.commands.length} idempotent commands; ` +
  `expected final active state ${commandPlan.expectedItemCount}/${commandPlan.expectedCanonicalHash}.`
);

for (const command of commandPlan.commands) {
  let result;
  if (recoveryApiUrl) {
    const response = await fetch(`${recoveryApiUrl}/api/v2/cupboard-command`, {
      method: "POST",
      headers: {
        accept: "application/json",
        "content-type": "application/json"
      },
      body: JSON.stringify(command),
      signal: AbortSignal.timeout(20_000)
    });
    result = await response.json().catch(() => null);
    if (!result || typeof result.status !== "string") {
      throw new Error(`Recovery command failed with HTTP ${response.status}.`);
    }
  } else {
    const [row] = await sql`
      SELECT cupboard_apply_command(
        ${householdId},
        ${command.id},
        ${command.deviceId},
        ${command.deviceName},
        ${command.kind},
        ${command.itemId},
        ${command.baseItemRevision},
        ${JSON.stringify(command.payload)}::jsonb,
        ${command.createdAt}::timestamptz
      ) AS result
    `;
    result = row.result;
  }
  if (!["accepted", "duplicate"].includes(result.status)) {
    throw new Error(
      `Recovery stopped on ${command.itemId}: ` +
      `${result.conflict?.reason || result.status}`
    );
  }
}

const finalItems = (await fetchItems({ activeOnly: true })).map((item) => ({
  id: item.id,
  name: item.name,
  quantityMilliunits: item.quantityMilliunits,
  lowLevelMilliunits: item.lowLevelMilliunits,
  category: item.category
}));
const finalHash = canonicalItemsHash(finalItems);
if (
  finalItems.length !== commandPlan.expectedItemCount ||
  finalHash !== commandPlan.expectedCanonicalHash
) {
  throw new Error(
    `Post-recovery verification failed: expected ` +
    `${commandPlan.expectedItemCount}/${commandPlan.expectedCanonicalHash}, got ` +
    `${finalItems.length}/${finalHash}.`
  );
}

console.log(`Recovery verified: ${finalItems.length} active items, canonical SHA-256 ${finalHash}.`);

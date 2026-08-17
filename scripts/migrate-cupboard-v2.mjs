import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import process from "node:process";
import { neon } from "@neondatabase/serverless";
import { canonicalItemsHash, transformLegacyExport } from "./cupboard-migration-core.mjs";

const argumentsSet = new Set(process.argv.slice(2));
const applyChanges = argumentsSet.has("--apply");
const backupPath = process.argv.slice(2).find((argument) => !argument.startsWith("--"));

if (!backupPath) {
  throw new Error("Usage: node scripts/migrate-cupboard-v2.mjs <backup.json> [--apply]");
}

const backup = JSON.parse(await readFile(backupPath, "utf8"));
const items = transformLegacyExport(backup);
const sourceHash = canonicalItemsHash(items);

if (!applyChanges) {
  console.log(`Dry run passed: ${items.length} items, canonical SHA-256 ${sourceHash}`);
  console.log("No database writes were made. Add --apply only during the controlled cutover.");
  process.exit(0);
}

const databaseUrl = process.env.DATABASE_URL;
const migrationId = process.env.CUPBOARD_MIGRATION_ID;
const householdId = process.env.CUPBOARD_HOUSEHOLD_ID || "az-cupboard";
if (!databaseUrl) throw new Error("DATABASE_URL is required for --apply.");
if (!migrationId || !/^[a-zA-Z0-9._-]{4,80}$/.test(migrationId)) {
  throw new Error("Set CUPBOARD_MIGRATION_ID to a stable cutover identifier.");
}

const sql = neon(databaseUrl);
const createdAt = backup?.data?.updatedAt || backup?.updatedAt || new Date().toISOString();

for (const item of items) {
  const itemDigest = createHash("sha256").update(item.id).digest("hex").slice(0, 20);
  const commandId = `migration-${migrationId}-${itemDigest}`;
  const payload = {
    item: {
      ...item,
      revision: 0,
      deletedAt: null,
      updatedAt: createdAt
    }
  };
  const [row] = await sql`
    SELECT cupboard_apply_command(
      ${householdId},
      ${commandId},
      ${"migration"},
      ${"Verified legacy import"},
      ${"createItem"},
      ${item.id},
      ${null},
      ${JSON.stringify(payload)}::jsonb,
      ${createdAt}::timestamptz
    ) AS result
  `;
  if (!['accepted', 'duplicate'].includes(row.result.status)) {
    throw new Error(`Migration stopped on item ${item.id}: ${row.result.conflict?.reason || row.result.status}`);
  }
}

const rows = await sql`
  SELECT jsonb_build_object(
    'id', id,
    'name', name,
    'quantityMilliunits', quantity_milliunits,
    'lowLevelMilliunits', low_level_milliunits,
    'category', category
  ) AS item
  FROM cupboard_items
  WHERE household_id = ${householdId} AND deleted_at IS NULL
  ORDER BY id
`;
const imported = rows.map((row) => row.item);
const importedHash = canonicalItemsHash(imported);
if (imported.length !== items.length || importedHash !== sourceHash) {
  throw new Error(
    `Verification failed: source ${items.length}/${sourceHash}, imported ${imported.length}/${importedHash}.`
  );
}

console.log(`Migration verified: ${imported.length} items, canonical SHA-256 ${importedHash}`);


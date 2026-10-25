import { basename } from "node:path";
import { readFile } from "node:fs/promises";
import {
  buildRecoveryPlan,
  normaliseRecoverySource
} from "./cupboard-recovery-plan-core.mjs";

const paths = process.argv.slice(2);
if (paths.length < 2) {
  throw new Error(
    "Usage: node scripts/plan-cupboard-recovery.mjs <freshest.json> <next.json> [older.json ...]"
  );
}

const sources = [];
for (const path of paths) {
  const value = JSON.parse(await readFile(path, "utf8"));
  sources.push(normaliseRecoverySource(basename(path), value));
}

const plan = buildRecoveryPlan(sources);
console.log(JSON.stringify(plan, null, 2));
console.error(
  `Read-only plan: ${plan.candidateItemCount} candidate items, ` +
  `${plan.missingFromPrimary.length} absent from the primary source, ` +
  `${plan.differingItems.length} field differences, ` +
  `${plan.nameCollisions.length} name collisions. No database writes were made.`
);

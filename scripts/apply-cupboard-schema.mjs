import { readFile } from "node:fs/promises";
import process from "node:process";
import { neon } from "@neondatabase/serverless";
import { splitSqlStatements } from "./sql-statements.mjs";

if (!process.argv.includes("--apply")) {
  throw new Error("Refusing to change a database without the explicit --apply flag.");
}

const databaseUrl = process.env.DATABASE_URL;
if (!databaseUrl) throw new Error("DATABASE_URL is required.");

const migration = await readFile(
  new URL("../database/001_cupboard_sync.sql", import.meta.url),
  "utf8"
);
const sql = neon(databaseUrl);
const statements = splitSqlStatements(migration);
const firstStatement = statements.shift()?.toUpperCase();
const lastStatement = statements.pop()?.toUpperCase();

if (firstStatement !== "BEGIN" || lastStatement !== "COMMIT") {
  throw new Error("The schema migration must be wrapped in BEGIN and COMMIT.");
}
if (statements.some((statement) => /^(BEGIN|COMMIT|ROLLBACK)\b/i.test(statement))) {
  throw new Error("The schema migration contains an unexpected transaction boundary.");
}

await sql.transaction(
  statements.map((statement) => sql`${sql.unsafe(statement)}`)
);
const [checks] = await sql.query(
  `SELECT
    to_regclass('public.cupboard_households') IS NOT NULL AS households,
    to_regclass('public.cupboard_items') IS NOT NULL AS items,
    to_regclass('public.cupboard_commands') IS NOT NULL AS commands,
    to_regclass('public.cupboard_meals') IS NOT NULL AS meals,
    to_regclass('public.cupboard_meal_commands') IS NOT NULL AS meal_commands,
    to_regprocedure('public.cupboard_apply_command(text,text,text,text,text,text,bigint,jsonb,timestamptz)') IS NOT NULL AS apply_command,
    to_regprocedure('public.cupboard_apply_meal_command(text,text,text,text,text,date,text,bigint,text,text,text,timestamptz)') IS NOT NULL AS apply_meal_command,
    to_regprocedure('public.cupboard_apply_meal_command(text,text,text,text,text,date,text,bigint,text,text,timestamptz)') IS NOT NULL AS legacy_apply_meal_command,
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'cupboard_meals' AND column_name = 'recipe_url'
    ) AS meal_recipe_url,
    EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'cupboard_meal_commands' AND column_name = 'recipe_url'
    ) AS command_recipe_url`,
  []
);
if (!Object.values(checks).every(Boolean)) {
  throw new Error("Schema verification failed after the migration.");
}
console.log("Cupboard V2 schema applied and verified.");

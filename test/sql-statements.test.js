import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

import { splitSqlStatements } from "../scripts/sql-statements.mjs";

test("splits SQL without breaking quoted values, comments or function bodies", () => {
  const statements = splitSqlStatements(`
    BEGIN;
    -- This semicolon is part of a comment;
    CREATE TABLE "odd;name" (value text DEFAULT 'one;two');
    /* Nested comments are legal here; /* still inside; */ done. */
    CREATE FUNCTION sample() RETURNS void AS $body$
    BEGIN
      PERFORM 'three;four';
    END;
    $body$ LANGUAGE plpgsql;
    COMMIT;
  `);

  assert.equal(statements.length, 4);
  assert.equal(statements[0], "BEGIN");
  assert.match(statements[1], /CREATE TABLE/);
  assert.match(statements[2], /PERFORM 'three;four';/);
  assert.equal(statements[3], "COMMIT");
});

test("the Cupboard schema remains one atomic migration with intact functions", async () => {
  const migration = await readFile(
    new URL("../database/001_cupboard_sync.sql", import.meta.url),
    "utf8"
  );
  const statements = splitSqlStatements(migration);

  assert.equal(statements[0], "BEGIN");
  assert.equal(statements.at(-1), "COMMIT");
  assert.equal(statements.length, 16);
  assert.equal(
    statements.filter((statement) => /CREATE OR REPLACE FUNCTION/i.test(statement)).length,
    5
  );
  assert.match(statements.at(-2), /NULL,\s*p_client_created_at\s*\)\s*\$\$/);
});

test("rejects an unterminated SQL construct", () => {
  assert.throws(
    () => splitSqlStatements("SELECT $$unterminated;"),
    /unterminated quoted value or comment/
  );
});

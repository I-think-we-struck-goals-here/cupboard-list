import test from "node:test";
import assert from "node:assert/strict";
import {
  canonicalItemsHash,
  parseMilliunits,
  transformLegacyExport
} from "../scripts/cupboard-migration-core.mjs";

test("legacy decimal quantities convert to exact integer milliunits", () => {
  assert.equal(parseMilliunits("1.25"), 1250);
  assert.equal(parseMilliunits("0,4"), 400);
  assert.equal(parseMilliunits("-1", { allowNegative: true }), -1000);
  assert.throws(() => parseMilliunits("1.2345"), /Cannot represent/);
  assert.throws(() => parseMilliunits("-1"), /Cannot represent/);
});

test("legacy exports transform deterministically and reject duplicate IDs", () => {
  const backup = {
    data: {
      items: [
        { id: "b", name: "Beans", quantity: "2", lowLevel: "1", category: "Cans" },
        { id: "a", name: "Apples", quantity: "0.5", lowLevel: "0", category: "Fruit" }
      ]
    }
  };
  const items = transformLegacyExport(backup);
  assert.deepEqual(items.map((item) => item.id), ["a", "b"]);
  assert.equal(items[0].quantityMilliunits, 500);
  assert.equal(canonicalItemsHash(items), canonicalItemsHash([...items].reverse()));

  backup.data.items[1].id = "b";
  assert.throws(() => transformLegacyExport(backup), /duplicate item ID/);
});


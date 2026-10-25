import assert from "node:assert/strict";
import test from "node:test";
import {
  buildRecoveryCommands,
  buildRecoveryPlan,
  normaliseRecoverySource
} from "../scripts/cupboard-recovery-plan-core.mjs";

function legacy(items) {
  return { data: { items } };
}

function item(id, name, quantity = "1") {
  return {
    id,
    name,
    quantity,
    lowLevel: "1",
    category: "Other"
  };
}

test("browser recovery is recognised and preserves its exact observation time", () => {
  const source = normaliseRecoverySource("Adiba browser", {
    source: "legacy-browser-local-storage",
    recoveredAt: "2026-08-15T01:00:00.000Z",
    lastLocalWriteAt: "2026-08-13T20:00:00.000Z",
    legacyState: { items: [item("a", "Salt", "1.25")] }
  });

  assert.equal(source.sourceType, "browser-recovery");
  assert.equal(source.observedAt, "2026-08-13T20:00:00.000Z");
  assert.equal(source.items[0].quantityMilliunits, 1250);
});

test("planner chooses the first source per ID and never hides absent items", () => {
  const browser = normaliseRecoverySource(
    "Adiba browser",
    legacy([item("shared", "Pasta", "3"), item("browser", "Salt")])
  );
  const live = normaliseRecoverySource("Live V2", {
    serverTime: "2026-08-15T01:00:00.000Z",
    items: [
      {
        id: "shared",
        name: "Pasta",
        quantityMilliunits: 2000,
        lowLevelMilliunits: 1000,
        category: "Other",
        deletedAt: null
      },
      {
        id: "live",
        name: "Paper towels",
        quantityMilliunits: 1000,
        lowLevelMilliunits: 1000,
        category: "Home",
        deletedAt: null
      }
    ]
  });
  const backup = normaliseRecoverySource(
    "65-item backup",
    legacy([item("older", "Kitchen roll"), item("duplicate-name", "salt")])
  );

  const plan = buildRecoveryPlan([browser, live, backup]);

  assert.equal(plan.candidateItemCount, 4);
  assert.equal(
    plan.candidateItems.find((value) => value.id === "shared").quantityMilliunits,
    3000
  );
  assert.deepEqual(
    plan.missingFromPrimary.map((value) => value.name),
    ["Kitchen roll", "Paper towels"]
  );
  assert.equal(plan.differingItems.length, 2);
  assert.equal(
    plan.differingItems.find((value) => value.id === "shared").chosenFrom,
    "Adiba browser"
  );
  assert.equal(plan.nameCollisions.length, 0);
  const saltProvenance = plan.provenance.find((value) => value.name === "Salt");
  assert.deepEqual(
    new Set(saltProvenance.sourceIds.map((value) => value.id)),
    new Set(["browser", "duplicate-name"])
  );
});

test("duplicate names within one source remain explicit collisions", () => {
  const first = normaliseRecoverySource(
    "primary",
    legacy([item("salt-one", "Salt"), item("salt-two", "salt")])
  );
  const second = normaliseRecoverySource("secondary", legacy([item("other", "Pepper")]));

  const plan = buildRecoveryPlan([first, second]);

  assert.equal(plan.candidateItemCount, 3);
  assert.equal(plan.nameCollisions.length, 1);
  assert.deepEqual(
    new Set(plan.nameCollisions[0].map((value) => value.id)),
    new Set(["salt-one", "salt-two"])
  );
});

test("planner rejects duplicate source labels", () => {
  const first = normaliseRecoverySource("same", legacy([item("a", "A")]));
  const second = normaliseRecoverySource("same", legacy([item("b", "B")]));
  assert.throws(() => buildRecoveryPlan([first, second]), /labels must be unique/);
});

test("command plan reuses the live ID when a browser item has the same unique name", () => {
  const browser = normaliseRecoverySource(
    "browser",
    legacy([item("browser-pasta", "Pasta", "3"), item("salt", "Salt")])
  );
  const fallback = normaliseRecoverySource("fallback", legacy([item("old", "Old item")]));
  const plan = buildRecoveryPlan([browser, fallback]);
  const commandPlan = buildRecoveryCommands({
    plan,
    recoveryId: "test-recovery",
    currentItems: [
      {
        id: "live-pasta",
        name: "Pasta",
        quantityMilliunits: 2000,
        lowLevelMilliunits: 1000,
        category: "Other",
        revision: 7,
        deletedAt: null
      }
    ]
  });

  assert.deepEqual(
    commandPlan.commands.map((command) => [command.kind, command.itemId]),
    [
      ["patchItem", "live-pasta"],
      ["createItem", "old"],
      ["createItem", "salt"]
    ]
  );
  assert.equal(commandPlan.commands[0].baseItemRevision, 7);
  assert.deepEqual(commandPlan.commands[0].payload.patch, { quantityMilliunits: 3000 });
  assert.equal(commandPlan.expectedItemCount, 3);
});

test("command plan restores a tombstone before patching its recovered value", () => {
  const primary = normaliseRecoverySource("browser", legacy([item("salt", "Salt", "2")]));
  const secondary = normaliseRecoverySource("fallback", legacy([item("pepper", "Pepper")]));
  const plan = buildRecoveryPlan([primary, secondary]);
  const commandPlan = buildRecoveryCommands({
    plan,
    recoveryId: "restore-test",
    currentItems: [
      {
        id: "salt",
        name: "Salt",
        quantityMilliunits: 1000,
        lowLevelMilliunits: 1000,
        category: "Other",
        revision: 4,
        deletedAt: "2026-08-14T12:00:00.000Z"
      }
    ]
  });

  assert.deepEqual(
    commandPlan.commands.map((command) => [command.kind, command.baseItemRevision]),
    [
      ["createItem", null],
      ["restoreItem", 4],
      ["patchItem", 5]
    ]
  );
  assert.equal(commandPlan.expectedItemCount, 2);
});

test("command planning stops on ambiguous current names before any write", () => {
  const primary = normaliseRecoverySource("browser", legacy([item("new", "Salt")]));
  const secondary = normaliseRecoverySource("fallback", legacy([item("pepper", "Pepper")]));
  const plan = buildRecoveryPlan([primary, secondary]);
  const duplicate = (id) => ({
    id,
    name: "Salt",
    quantityMilliunits: 1000,
    lowLevelMilliunits: 1000,
    category: "Other",
    revision: 1,
    deletedAt: null
  });

  assert.throws(
    () => buildRecoveryCommands({
      plan,
      recoveryId: "ambiguous-test",
      currentItems: [duplicate("one"), duplicate("two")]
    }),
    /ambiguous matches/
  );
});

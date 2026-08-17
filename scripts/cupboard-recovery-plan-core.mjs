import { createHash } from "node:crypto";
import { canonicalItemsHash, transformLegacyExport } from "./cupboard-migration-core.mjs";

const itemFields = [
  "name",
  "quantityMilliunits",
  "lowLevelMilliunits",
  "category"
];

function normaliseV2Items(items) {
  const ids = new Set();
  return items.map((value) => {
    const item = {
      id: String(value?.id ?? "").trim(),
      name: String(value?.name ?? "").trim(),
      quantityMilliunits: Number(value?.quantityMilliunits),
      lowLevelMilliunits: Number(value?.lowLevelMilliunits),
      category: String(value?.category ?? "").trim()
    };
    if (!item.id || ids.has(item.id)) {
      throw new TypeError("Source contains a missing or duplicate item ID.");
    }
    if (!item.name || item.name.length > 120) {
      throw new TypeError(`Item ${item.id} has an invalid name.`);
    }
    if (!item.category || item.category.length > 80) {
      throw new TypeError(`Item ${item.id} has an invalid category.`);
    }
    if (
      !Number.isSafeInteger(item.quantityMilliunits) ||
      item.quantityMilliunits < 0 ||
      !Number.isSafeInteger(item.lowLevelMilliunits)
    ) {
      throw new TypeError(`Item ${item.id} has an invalid exact quantity.`);
    }
    ids.add(item.id);
    return item;
  }).sort((a, b) => a.id.localeCompare(b.id));
}

export function normaliseRecoverySource(label, value) {
  if (!label || typeof label !== "string") {
    throw new TypeError("Every recovery source needs a label.");
  }

  let items;
  let observedAt = null;
  let sourceType;
  if (value?.source === "legacy-browser-local-storage") {
    items = transformLegacyExport(value.legacyState);
    observedAt = value.lastLocalWriteAt || value.recoveredAt || null;
    sourceType = "browser-recovery";
  } else if (
    Array.isArray(value?.items) &&
    value.items.every((item) => Object.hasOwn(item ?? {}, "quantityMilliunits"))
  ) {
    items = normaliseV2Items(value.items.filter((item) => !item.deletedAt));
    observedAt = value.serverTime || null;
    sourceType = "v2-snapshot";
  } else {
    items = transformLegacyExport(value);
    observedAt = value?.data?.updatedAt || value?.updatedAt || null;
    sourceType = "legacy-export";
  }

  return {
    label,
    sourceType,
    observedAt,
    itemCount: items.length,
    canonicalHash: canonicalItemsHash(items),
    items
  };
}

function itemKey(item) {
  return JSON.stringify(itemFields.map((field) => item[field]));
}

function normalisedName(name) {
  return name.trim().toLocaleLowerCase("en-GB");
}

export function buildRecoveryPlan(sources) {
  if (!Array.isArray(sources) || sources.length < 2) {
    throw new TypeError("Recovery planning needs at least two ordered sources.");
  }
  const labels = new Set();
  for (const source of sources) {
    if (labels.has(source.label)) throw new TypeError("Recovery source labels must be unique.");
    labels.add(source.label);
  }

  const logicalItems = [];
  for (const source of sources) {
    for (const item of source.items) {
      let logicalItem = logicalItems.find((entry) =>
        entry.variants.some((variant) => variant.item.id === item.id)
      );
      if (!logicalItem) {
        const nameMatches = logicalItems.filter((entry) =>
          normalisedName(entry.variants[0].item.name) === normalisedName(item.name) &&
          !entry.variants.some((variant) => variant.source === source.label)
        );
        if (nameMatches.length === 1) logicalItem = nameMatches[0];
      }
      if (logicalItem) {
        logicalItem.variants.push({ source: source.label, item });
      } else {
        logicalItems.push({ variants: [{ source: source.label, item }] });
      }
    }
  }

  const candidateItems = [];
  const provenance = [];
  const differingItems = [];
  const missingFromPrimary = [];
  const primaryIds = new Set(sources[0].items.map((item) => item.id));

  for (const { variants } of logicalItems) {
    const chosen = variants[0];
    const id = chosen.item.id;
    candidateItems.push(chosen.item);
    provenance.push({
      id,
      name: chosen.item.name,
      chosenFrom: chosen.source,
      presentIn: variants.map((variant) => variant.source),
      sourceIds: variants.map((variant) => ({
        source: variant.source,
        id: variant.item.id
      }))
    });

    const uniqueVariants = new Map();
    for (const variant of variants) {
      const key = itemKey(variant.item);
      const grouped = uniqueVariants.get(key) ?? {
        item: variant.item,
        sources: []
      };
      grouped.sources.push(variant.source);
      uniqueVariants.set(key, grouped);
    }
    if (uniqueVariants.size > 1) {
      differingItems.push({
        id,
        name: chosen.item.name,
        chosenFrom: chosen.source,
        variants: Array.from(uniqueVariants.values())
      });
    }
    if (!variants.some((variant) => primaryIds.has(variant.item.id))) {
      missingFromPrimary.push({
        id,
        name: chosen.item.name,
        presentIn: variants.map((variant) => variant.source)
      });
    }
  }

  candidateItems.sort((a, b) => a.id.localeCompare(b.id));
  provenance.sort((a, b) => a.name.localeCompare(b.name, "en-GB"));
  differingItems.sort((a, b) => a.name.localeCompare(b.name, "en-GB"));
  missingFromPrimary.sort((a, b) => a.name.localeCompare(b.name, "en-GB"));

  const itemsByName = new Map();
  for (const item of candidateItems) {
    const key = normalisedName(item.name);
    const values = itemsByName.get(key) ?? [];
    values.push({ id: item.id, name: item.name });
    itemsByName.set(key, values);
  }
  const nameCollisions = Array.from(itemsByName.values())
    .filter((values) => new Set(values.map((value) => value.id)).size > 1)
    .sort((a, b) => a[0].name.localeCompare(b[0].name, "en-GB"));

  return {
    schemaVersion: 1,
    policy: "First source wins per matching ID or unique normalised name; unmatched items are retained as review candidates.",
    primarySource: sources[0].label,
    sources: sources.map(({ items: _items, ...source }) => source),
    candidateItemCount: candidateItems.length,
    candidateCanonicalHash: canonicalItemsHash(candidateItems),
    missingFromPrimary,
    differingItems,
    nameCollisions,
    provenance,
    candidateItems
  };
}

function stableCommandId(recoveryId, kind, itemId, baseItemRevision, payload) {
  const digest = createHash("sha256")
    .update(JSON.stringify({ kind, itemId, baseItemRevision, payload }))
    .digest("hex")
    .slice(0, 24);
  return `recovery-${recoveryId}-${kind}-${digest}`;
}

function recoveryCommand(recoveryId, kind, itemId, baseItemRevision, payload) {
  return {
    id: stableCommandId(recoveryId, kind, itemId, baseItemRevision, payload),
    deviceId: "recovery",
    deviceName: "Verified browser recovery",
    kind,
    itemId,
    baseItemRevision,
    payload,
    createdAt: new Date().toISOString()
  };
}

export function buildRecoveryCommands({ plan, currentItems, recoveryId }) {
  if (!plan || !Array.isArray(plan.candidateItems)) {
    throw new TypeError("A validated recovery plan is required.");
  }
  if (plan.nameCollisions?.length) {
    throw new TypeError("Resolve recovery-plan name collisions before creating commands.");
  }
  if (!/^[a-zA-Z0-9._-]{4,80}$/.test(recoveryId ?? "")) {
    throw new TypeError("Recovery ID must be a stable 4-80 character identifier.");
  }
  if (!Array.isArray(currentItems)) {
    throw new TypeError("Current database items are required.");
  }

  const currentById = new Map();
  for (const value of currentItems) {
    const item = {
      id: String(value.id),
      name: String(value.name),
      quantityMilliunits: Number(value.quantityMilliunits),
      lowLevelMilliunits: Number(value.lowLevelMilliunits),
      category: String(value.category),
      revision: Number(value.revision),
      deletedAt: value.deletedAt || null
    };
    if (
      !item.id ||
      currentById.has(item.id) ||
      !Number.isSafeInteger(item.quantityMilliunits) ||
      !Number.isSafeInteger(item.lowLevelMilliunits) ||
      !Number.isSafeInteger(item.revision) ||
      item.revision < 1
    ) {
      throw new TypeError("Current database contains an invalid item.");
    }
    currentById.set(item.id, item);
  }

  const usedCurrentIds = new Set();
  const commands = [];
  const expectedActive = new Map(
    Array.from(currentById.values())
      .filter((item) => !item.deletedAt)
      .map((item) => [item.id, item])
  );

  for (const desired of plan.candidateItems) {
    let current = currentById.get(desired.id);
    if (current && usedCurrentIds.has(current.id)) current = null;
    if (!current) {
      const matches = Array.from(currentById.values()).filter((item) =>
        !usedCurrentIds.has(item.id) &&
        normalisedName(item.name) === normalisedName(desired.name)
      );
      if (matches.length > 1) {
        throw new TypeError(`Current database has ambiguous matches for ${desired.name}.`);
      }
      current = matches[0] ?? null;
    }

    if (!current) {
      const payload = {
        item: {
          ...desired,
          revision: 0,
          deletedAt: null,
          updatedAt: null
        }
      };
      commands.push(recoveryCommand(recoveryId, "createItem", desired.id, null, payload));
      expectedActive.set(desired.id, {
        ...desired,
        revision: 1,
        deletedAt: null
      });
      continue;
    }

    usedCurrentIds.add(current.id);
    let projected = { ...current };
    if (projected.deletedAt) {
      commands.push(
        recoveryCommand(recoveryId, "restoreItem", projected.id, projected.revision, {})
      );
      projected.deletedAt = null;
      projected.revision += 1;
    }

    const patch = {};
    for (const field of itemFields) {
      if (projected[field] !== desired[field]) patch[field] = desired[field];
    }
    if (Object.keys(patch).length) {
      const payload = { patch };
      commands.push(
        recoveryCommand(recoveryId, "patchItem", projected.id, projected.revision, payload)
      );
      Object.assign(projected, patch);
      projected.revision += 1;
    }
    expectedActive.set(projected.id, projected);
  }

  const expectedItems = Array.from(expectedActive.values()).map((item) => ({
    id: item.id,
    name: item.name,
    quantityMilliunits: item.quantityMilliunits,
    lowLevelMilliunits: item.lowLevelMilliunits,
    category: item.category
  }));
  return {
    commands,
    expectedItemCount: expectedItems.length,
    expectedCanonicalHash: canonicalItemsHash(expectedItems),
    expectedItems: expectedItems.sort((a, b) => a.id.localeCompare(b.id))
  };
}

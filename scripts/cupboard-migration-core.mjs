import { createHash } from "node:crypto";

export function parseMilliunits(value, { allowNegative = false } = {}) {
  const normalized = String(value ?? "").trim().replace(",", ".");
  const match = normalized.match(/^(-?)(\d+)(?:\.(\d{1,3}))?$/);
  if (!match || (!allowNegative && match[1] === "-")) {
    throw new TypeError(`Cannot represent quantity "${normalized}" as milliunits.`);
  }
  const sign = match[1] === "-" ? -1n : 1n;
  const whole = BigInt(match[2]);
  const fraction = BigInt((match[3] || "").padEnd(3, "0"));
  const result = sign * (whole * 1000n + fraction);
  const number = Number(result);
  if (!Number.isSafeInteger(number)) {
    throw new RangeError("Quantity is outside the supported range.");
  }
  return number;
}

export function transformLegacyExport(value) {
  const data = value?.data ?? value;
  if (!data || !Array.isArray(data.items)) {
    throw new TypeError("Backup does not contain a cupboard item array.");
  }

  const ids = new Set();
  const items = data.items.map((item) => {
    const id = String(item?.id ?? "").trim();
    const name = String(item?.name ?? "").trim();
    const category = String(item?.category ?? "").trim();
    if (!id || ids.has(id)) throw new TypeError("Backup contains a missing or duplicate item ID.");
    if (!name || name.length > 120) throw new TypeError(`Item ${id} has an invalid name.`);
    if (!category || category.length > 80) throw new TypeError(`Item ${id} has an invalid category.`);
    ids.add(id);
    return {
      id,
      name,
      quantityMilliunits: parseMilliunits(item.quantity),
      lowLevelMilliunits: parseMilliunits(item.lowLevel, { allowNegative: true }),
      category
    };
  });
  return items.sort((a, b) => a.id.localeCompare(b.id));
}

export function canonicalItemsHash(items) {
  const canonical = [...items]
    .map(({ id, name, quantityMilliunits, lowLevelMilliunits, category }) => ({
      id,
      name,
      quantityMilliunits,
      lowLevelMilliunits,
      category
    }))
    .sort((a, b) => a.id.localeCompare(b.id));
  return createHash("sha256").update(JSON.stringify(canonical)).digest("hex");
}


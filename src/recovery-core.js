export const LEGACY_STORAGE_KEY = "cupboard-app-state-v1";
export const LEGACY_LAST_WRITE_KEY = "cupboard-app-last-local-write-v1";

export function parseLegacyBrowserState(rawState) {
  if (!rawState) {
    const error = new Error("No legacy browser state was found.");
    error.code = "NO_LEGACY_STATE";
    throw error;
  }

  const parsed = JSON.parse(rawState);
  if (!Array.isArray(parsed?.items)) {
    throw new Error("Legacy browser state does not contain an item list.");
  }

  for (const item of parsed.items) {
    if (
      !item ||
      typeof item.id !== "string" ||
      typeof item.name !== "string" ||
      typeof item.category !== "string"
    ) {
      throw new Error("Legacy browser state contains an invalid item.");
    }
  }

  return parsed;
}

export function createRecoveryPayload({
  legacyState,
  lastLocalWriteAt,
  origin,
  recoveredAt = new Date().toISOString()
}) {
  return {
    schemaVersion: 1,
    source: "legacy-browser-local-storage",
    origin,
    recoveredAt,
    lastLocalWriteAt: lastLocalWriteAt || null,
    storageKey: LEGACY_STORAGE_KEY,
    legacyState
  };
}

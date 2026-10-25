const RECORD_KINDS = new Set(["reminder", "leaveSettings", "leaveBooking"]);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const RECORD_ID = /^[A-Za-z0-9_-]{1,128}$/;

function boundedText(value, max) {
  return typeof value === "string" && value.trim().length > 0 && value.length <= max;
}

// Payload rules also live in SQL so migrations, seed imports and every API caller
// use the same authoritative validation, inside the write transaction.
export function validPlanningCommand(command) {
  if (!command || typeof command !== "object" || Array.isArray(command)) return false;
  if (typeof command.id !== "string" || !UUID.test(command.id) ||
      typeof command.recordId !== "string" || !RECORD_ID.test(command.recordId)) return false;
  if (!boundedText(command.deviceId, 128) || !boundedText(command.deviceName, 160)) return false;
  if (!RECORD_KINDS.has(command.recordKind) || !["put", "delete"].includes(command.kind)) return false;
  if (command.baseRevision != null && (!Number.isSafeInteger(command.baseRevision) || command.baseRevision <= 0)) return false;
  if (command.kind === "delete" && command.baseRevision == null) return false;
  if (typeof command.createdAt !== "string" ||
      !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$/.test(command.createdAt) ||
      !Number.isFinite(Date.parse(command.createdAt))) return false;
  if (command.kind === "put") {
    if (!command.payload || typeof command.payload !== "object" || Array.isArray(command.payload)) return false;
    try {
      if (Buffer.byteLength(JSON.stringify(command.payload), "utf8") > 32768) return false;
    } catch { return false; }
  }
  return true;
}

export function sendPlanningError(res, error) {
  const invalid = new Set(["22007", "22008", "22003", "22023", "22P02", "23502", "23514"]);
  const status = invalid.has(error?.code) ? 400 : 503;
  res.status(status).setHeader("content-type", "application/json; charset=utf-8");
  return res.send(JSON.stringify({ error: status === 400
    ? "Invalid planning command. Check the dates and details."
    : "The shared planning database is temporarily unavailable." }));
}

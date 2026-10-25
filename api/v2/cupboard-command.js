import {
  getSql,
  householdId,
  methodNotAllowed,
  parseBody,
  sendDatabaseError,
  sendJson,
  setHeaders
} from "../_cupboard-v2.js";

const COMMAND_KINDS = new Set([
  "createItem",
  "adjustQuantity",
  "setQuantity",
  "patchItem",
  "deleteItem",
  "restoreItem"
]);

function validCommand(command) {
  return Boolean(
    command &&
      typeof command.id === "string" &&
      command.id.length >= 8 &&
      typeof command.deviceId === "string" &&
      command.deviceId.length >= 1 &&
      typeof command.deviceName === "string" &&
      command.deviceName.length >= 1 &&
      COMMAND_KINDS.has(command.kind) &&
      typeof command.itemId === "string" &&
      command.itemId.length >= 1 &&
      command.payload &&
      typeof command.payload === "object" &&
      typeof command.createdAt === "string"
  );
}

export default async function handler(req, res) {
  setHeaders(req, res, ["POST"]);

  if (req.method === "OPTIONS") return res.status(204).end();
  if (req.method !== "POST") return methodNotAllowed(res, ["POST"]);

  const command = parseBody(req);
  if (!validCommand(command)) {
    return sendJson(res, 400, { error: "Invalid cupboard command." });
  }

  try {
    const sql = getSql();
    const [row] = await sql`
      SELECT cupboard_apply_command(
        ${householdId()},
        ${command.id},
        ${command.deviceId},
        ${command.deviceName},
        ${command.kind},
        ${command.itemId},
        ${command.baseItemRevision ?? null},
        ${JSON.stringify(command.payload)}::jsonb,
        ${command.createdAt}::timestamptz
      ) AS result
    `;
    const statusCode = row.result.status === "conflict" ? 409 : 200;
    return sendJson(res, statusCode, row.result);
  } catch (error) {
    return sendDatabaseError(res, error);
  }
}


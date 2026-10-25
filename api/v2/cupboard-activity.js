import {
  getSql,
  householdId,
  methodNotAllowed,
  sendDatabaseError,
  sendJson,
  setHeaders
} from "../_cupboard-v2.js";

export default async function handler(req, res) {
  setHeaders(req, res, ["GET"]);

  if (req.method === "OPTIONS") return res.status(204).end();
  if (req.method !== "GET") return methodNotAllowed(res, ["GET"]);

  const requestedLimit = Number(req.query?.limit ?? 100);
  const limit = Number.isInteger(requestedLimit)
    ? Math.max(1, Math.min(requestedLimit, 200))
    : 100;

  try {
    const sql = getSql();
    const rows = await sql`
      SELECT jsonb_build_object(
        'id', id,
        'deviceId', device_id,
        'deviceName', device_name,
        'kind', kind,
        'itemId', item_id,
        'itemName', item_name,
        'status', status,
        'householdRevision', household_revision,
        'acceptedAt', accepted_at
      ) AS entry
      FROM cupboard_commands
      WHERE household_id = ${householdId()}
      ORDER BY accepted_at DESC, id DESC
      LIMIT ${limit}
    `;
    return sendJson(res, 200, rows.map((row) => row.entry));
  } catch (error) {
    return sendDatabaseError(res, error);
  }
}

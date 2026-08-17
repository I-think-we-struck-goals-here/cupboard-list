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

  try {
    const sql = getSql();
    const [row] = await sql`
      SELECT jsonb_build_object(
        'householdRevision', COALESCE(h.revision, 0),
        'items', COALESCE(
          (
            SELECT jsonb_agg(cupboard_item_to_json(i) ORDER BY i.id)
            FROM cupboard_items i
            WHERE i.household_id = ${householdId()}
          ),
          '[]'::jsonb
        ),
        'serverTime', clock_timestamp()
      ) AS snapshot
      FROM (SELECT 1) seed
      LEFT JOIN cupboard_households h ON h.id = ${householdId()}
    `;
    const snapshot = row.snapshot;
    const etag = `"r${snapshot.householdRevision}"`;
    res.setHeader("etag", etag);

    if (req.headers["if-none-match"] === etag) {
      return res.status(304).end();
    }
    return sendJson(res, 200, snapshot);
  } catch (error) {
    return sendDatabaseError(res, error);
  }
}


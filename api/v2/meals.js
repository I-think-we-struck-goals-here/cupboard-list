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
        'meals', COALESCE(
          (
            SELECT jsonb_agg(cupboard_meal_to_json(m) ORDER BY m.day_key, m.meal_kind)
            FROM cupboard_meals m
            WHERE m.household_id = ${householdId()}
          ),
          '[]'::jsonb
        ),
        'serverTime', clock_timestamp()
      ) AS snapshot
      FROM (SELECT 1) seed
      LEFT JOIN cupboard_households h ON h.id = ${householdId()}
    `;
    return sendJson(res, 200, row.snapshot);
  } catch (error) {
    return sendDatabaseError(res, error);
  }
}

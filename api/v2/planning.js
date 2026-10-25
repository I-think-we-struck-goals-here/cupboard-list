import { getSql, householdId, methodNotAllowed, sendJson, setHeaders } from "../_cupboard-v2.js";
import { sendPlanningError } from "../_planning-core.js";

export default async function handler(req, res) {
  setHeaders(req, res, ["GET"]);
  if (req.method === "OPTIONS") return res.status(204).end();
  if (req.method !== "GET") return methodNotAllowed(res, ["GET"]);
  try {
    const sql = getSql();
    const [row] = await sql`SELECT planning_snapshot(${householdId()}) AS snapshot`;
    return sendJson(res, 200, row.snapshot);
  } catch (error) {
    return sendPlanningError(res, error);
  }
}

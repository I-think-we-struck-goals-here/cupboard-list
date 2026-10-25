import { getSql, householdId, methodNotAllowed, parseBody, sendJson, setHeaders } from "../_cupboard-v2.js";
import { sendPlanningError, validPlanningCommand } from "../_planning-core.js";

export default async function handler(req, res) {
  setHeaders(req, res, ["POST"]);
  if (req.method === "OPTIONS") return res.status(204).end();
  if (req.method !== "POST") return methodNotAllowed(res, ["POST"]);
  const command = parseBody(req);
  if (!validPlanningCommand(command)) return sendJson(res, 400, { error: "Invalid planning command." });
  try {
    const sql = getSql();
    const [row] = await sql`
      SELECT planning_apply_command(
        ${householdId()}, ${command.id}::uuid, ${command.deviceId}, ${command.deviceName},
        ${command.kind}, ${command.recordId}, ${command.recordKind},
        ${command.baseRevision ?? null}::bigint, ${JSON.stringify(command.payload ?? null)}::jsonb,
        ${command.createdAt}::timestamptz
      ) AS result
    `;
    return sendJson(res, row.result.status === "conflict" ? 409 : 200, row.result);
  } catch (error) {
    return sendPlanningError(res, error);
  }
}

import {
  getSql,
  householdId,
  methodNotAllowed,
  parseBody,
  sendDatabaseError,
  sendJson,
  setHeaders
} from "../_cupboard-v2.js";

const KINDS = new Set(["setMeal", "clearMeal"]);
const MEAL_KINDS = new Set(["lunch", "dinner"]);
const AUDIENCES = new Set(["both", "zac", "adiba"]);

function validRecipeURL(value) {
  if (value == null || value === "") return true;
  if (typeof value !== "string" || value.trim().length > 2048) return false;
  try {
    const url = new URL(value.trim());
    return url.protocol === "https:" || url.protocol === "http:";
  } catch {
    return false;
  }
}

function validCommand(command) {
  if (!command || typeof command !== "object") return false;
  if (
    typeof command.id !== "string" || command.id.length < 8 ||
    typeof command.deviceId !== "string" || command.deviceId.length < 1 ||
    typeof command.deviceName !== "string" || command.deviceName.length < 1 ||
    !KINDS.has(command.kind) ||
    typeof command.dayKey !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(command.dayKey) ||
    !MEAL_KINDS.has(command.mealKind) ||
    typeof command.createdAt !== "string"
  ) return false;

  if (command.kind === "setMeal") {
    return typeof command.title === "string" &&
      command.title.trim().length >= 1 && command.title.trim().length <= 240 &&
      AUDIENCES.has(command.audience) &&
      validRecipeURL(command.recipeURL);
  }
  return true;
}

export default async function handler(req, res) {
  setHeaders(req, res, ["POST"]);
  if (req.method === "OPTIONS") return res.status(204).end();
  if (req.method !== "POST") return methodNotAllowed(res, ["POST"]);

  const command = parseBody(req);
  if (!validCommand(command)) {
    return sendJson(res, 400, { error: "Invalid meal command." });
  }

  try {
    const sql = getSql();
    const [row] = await sql`
      SELECT cupboard_apply_meal_command(
        ${householdId()}, ${command.id}, ${command.deviceId}, ${command.deviceName},
        ${command.kind}, ${command.dayKey}::date, ${command.mealKind},
        ${command.baseMealRevision ?? null}, ${command.title ?? null},
        ${command.audience ?? null}, ${command.recipeURL ?? null},
        ${command.createdAt}::timestamptz
      ) AS result
    `;
    return sendJson(res, row.result.status === "conflict" ? 409 : 200, row.result);
  } catch (error) {
    return sendDatabaseError(res, error);
  }
}

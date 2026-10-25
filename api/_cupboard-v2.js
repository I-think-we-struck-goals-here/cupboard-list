import { neon } from "@neondatabase/serverless";

const HOUSEHOLD_ID = process.env.CUPBOARD_HOUSEHOLD_ID || "az-cupboard";
const ALLOWED_ORIGINS = new Set([
  "https://cupboard-list-site.vercel.app",
  "http://localhost:5173",
  "http://127.0.0.1:5173",
  ...(process.env.CUPBOARD_ALLOWED_ORIGINS || "")
    .split(",")
    .map((origin) => origin.trim())
    .filter(Boolean)
]);

let sqlClient;

export function getSql() {
  const databaseUrl = process.env.DATABASE_URL;
  if (!databaseUrl) {
    throw new Error("DATABASE_URL is not configured.");
  }
  sqlClient ||= neon(databaseUrl);
  return sqlClient;
}

export function householdId() {
  return HOUSEHOLD_ID;
}

export function setHeaders(req, res, methods) {
  const origin = req.headers.origin;
  if (origin && ALLOWED_ORIGINS.has(origin)) {
    res.setHeader("access-control-allow-origin", origin);
    res.setHeader("vary", "Origin");
  }
  res.setHeader("access-control-allow-methods", `${methods.join(", ")}, OPTIONS`);
  res.setHeader("access-control-allow-headers", "Content-Type, If-None-Match");
  res.setHeader("cache-control", "private, no-store, max-age=0");
  res.setHeader("x-content-type-options", "nosniff");
}

export function sendJson(res, statusCode, payload) {
  res
    .status(statusCode)
    .setHeader("content-type", "application/json; charset=utf-8");
  res.send(JSON.stringify(payload));
}

export function parseBody(req) {
  if (!req.body) return null;
  if (typeof req.body === "object") return req.body;
  try {
    return JSON.parse(req.body);
  } catch {
    return null;
  }
}

export function sendDatabaseError(res, error) {
  const invalidRequestCodes = new Set([
    "22007",
    "22003",
    "22023",
    "22P02",
    "23502",
    "23514"
  ]);
  const statusCode = invalidRequestCodes.has(error?.code) ? 400 : 503;
  const message =
    statusCode === 400
      ? error.message
      : "The shared cupboard database is temporarily unavailable.";
  return sendJson(res, statusCode, { error: message });
}

export function methodNotAllowed(res, methods) {
  res.setHeader("allow", [...methods, "OPTIONS"].join(", "));
  return sendJson(res, 405, { error: "Method not allowed." });
}

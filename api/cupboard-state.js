function sendJson(res, statusCode, payload) {
  res
    .status(statusCode)
    .setHeader("content-type", "application/json; charset=utf-8")
    .setHeader("cache-control", "no-store, max-age=0")
    .setHeader("x-content-type-options", "nosniff");
  res.send(JSON.stringify(payload));
}

export default async function handler(req, res) {
  res.setHeader("access-control-allow-methods", "GET, POST, PUT, OPTIONS");
  res.setHeader("access-control-allow-headers", "Content-Type");

  if (req.method === "OPTIONS") {
    return res.status(204).end();
  }

  if (["GET", "POST", "PUT"].includes(req.method)) {
    return sendJson(res, 410, {
      error: "The website cupboard is retired. Use the native iPhone app."
    });
  }

  res.setHeader("allow", "GET, POST, PUT, OPTIONS");
  return sendJson(res, 405, { error: "Method not allowed." });
}

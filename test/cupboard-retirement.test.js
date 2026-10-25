import test from "node:test";
import assert from "node:assert/strict";
import handler from "../api/cupboard-state.js";

function responseRecorder() {
  return {
    statusCode: 200,
    headers: {},
    body: "",
    status(code) {
      this.statusCode = code;
      return this;
    },
    setHeader(name, value) {
      this.headers[name.toLowerCase()] = value;
      return this;
    },
    send(body) {
      this.body = body;
      return this;
    },
    end() {
      return this;
    }
  };
}

test("the legacy website API refuses reads and writes after cutover", async () => {
  for (const method of ["GET", "POST", "PUT"]) {
    const response = responseRecorder();
    await handler({ method }, response);
    assert.equal(response.statusCode, 410);
    assert.match(JSON.parse(response.body).error, /native iPhone app/);
  }
});


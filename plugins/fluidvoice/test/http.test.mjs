import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { chmodSync } from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { createCliRunner } from "../server/cli.mjs";
import { assertLoopbackHost, startHttp } from "../server/http.mjs";
import { handleMessage } from "../server/protocol.mjs";
import { callTool } from "../server/tools.mjs";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const fixture = path.join(root, "test/fixture-cli.mjs");
const serverPath = path.join(root, "server/index.mjs");

async function post(port, body, headers = {}) {
  const response = await fetch(`http://127.0.0.1:${port}/mcp`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      accept: "application/json, text/event-stream",
      ...headers,
    },
    body: JSON.stringify(body),
  });
  const text = await response.text();
  return { response, text, json: text ? JSON.parse(text) : null };
}

test("loopback HTTP initialize and tools/call use the fixture CLI", async () => {
  chmodSync(fixture, 0o755);
  const runCli = createCliRunner({ ...process.env, FLUIDVOICE_BIN: fixture });
  const server = await startHttp({
    host: "127.0.0.1",
    port: 0,
    handle: (message, state) => handleMessage(message, {
      callTool: (name, args) => callTool(name, args, { runCli }),
      state,
    }),
  });
  try {
    const port = server.address().port;
    const forbidden = await fetch(`http://127.0.0.1:${port}/mcp`, {
      method: "POST",
      headers: { origin: "https://evil.example", "content-type": "application/json", accept: "application/json" },
      body: "{}",
    });
    assert.equal(forbidden.status, 403);

    const opened = await post(port, {
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "2025-03-26", capabilities: {} },
    });
    assert.equal(opened.response.status, 200);
    assert.equal(opened.json.result.protocolVersion, "2025-03-26");
    const session = opened.response.headers.get("mcp-session-id");
    assert.ok(session);

    const called = await post(
      port,
      { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "status", arguments: {} } },
      { "mcp-session-id": session },
    );
    assert.equal(called.json.result.isError, false);
    assert.deepEqual(JSON.parse(called.json.result.content[0].text), { access: true, meetings: 1 });

    const events = await fetch(`http://127.0.0.1:${port}/mcp`, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        accept: "text/event-stream",
        "mcp-session-id": session,
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 3, method: "ping" }),
    });
    const streamed = await events.text();
    assert.equal(events.headers.get("content-type"), "text/event-stream");
    assert.match(streamed, /^event: message\ndata: /);

    const get = await fetch(`http://127.0.0.1:${port}/mcp`);
    assert.equal(get.status, 405);

    const withoutSession = await post(port, {
      jsonrpc: "2.0",
      id: 4,
      method: "tools/call",
      params: { name: "status", arguments: {} },
    });
    assert.equal(withoutSession.json.result.isError, false);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
});

test("the HTTP server refuses a non-loopback address", async () => {
  assert.throws(() => assertLoopbackHost("0.0.0.0"), /Refusing to listen/);
  const child = spawn(process.execPath, [serverPath, "--http", "--host", "0.0.0.0", "--port", "9"], {
    stdio: ["ignore", "ignore", "pipe"],
  });
  const stderr = [];
  child.stderr.on("data", (chunk) => stderr.push(chunk));
  const code = await new Promise((resolve) => child.once("exit", resolve));
  assert.notEqual(code, 0);
  assert.match(Buffer.concat(stderr).toString("utf8"), /Refusing to listen/);
});

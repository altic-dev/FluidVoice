import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { chmodSync } from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const server = path.join(root, "server/index.mjs");
const fixture = path.join(root, "test/fixture-cli.mjs");

function openServer() {
  chmodSync(fixture, 0o755);
  const child = spawn(process.execPath, [server], {
    env: { ...process.env, FLUIDVOICE_BIN: fixture },
    stdio: ["pipe", "pipe", "pipe"],
  });
  let stderr = "";
  child.stderr.on("data", (chunk) => {
    stderr += chunk.toString("utf8");
  });
  const inbox = [];
  const waiters = [];
  let buffer = "";
  child.stdout.on("data", (chunk) => {
    buffer += chunk.toString("utf8");
    let newline = buffer.indexOf("\n");
    while (newline >= 0) {
      const line = buffer.slice(0, newline).trim();
      buffer = buffer.slice(newline + 1);
      if (line) {
        const message = JSON.parse(line);
        const waiter = waiters.shift();
        if (waiter) waiter(message);
        else inbox.push(message);
      }
      newline = buffer.indexOf("\n");
    }
  });
  return {
    child,
    stderr: () => stderr,
    send(message) {
      child.stdin.write(`${JSON.stringify(message)}\n`);
    },
    next() {
      const queued = inbox.shift();
      if (queued) return Promise.resolve(queued);
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`no MCP response\n${stderr}`)), 5_000);
        waiters.push((message) => {
          clearTimeout(timer);
          resolve(message);
        });
      });
    },
  };
}

test("stdio MCP initialize, tools/list, and tools/call against the fixture CLI", async () => {
  const client = openServer();
  try {
    client.send({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "0" } },
    });
    const initialized = await client.next();
    assert.equal(initialized.id, 1);
    assert.equal(initialized.result.protocolVersion, "2025-06-18");
    assert.equal(initialized.result.serverInfo.name, "fluidvoice");
    assert.match(initialized.result.instructions, /does not write or delete/);

    client.send({ jsonrpc: "2.0", method: "notifications/initialized" });
    client.send({ jsonrpc: "2.0", id: 2, method: "tools/list" });
    const listed = await client.next();
    const names = listed.result.tools.map((entry) => entry.name);
    assert.deepEqual(names, [
      "status",
      "list_meetings",
      "get_meeting",
      "get_summary",
      "search_transcripts",
      "search",
      "fetch",
    ]);
    for (const entry of listed.result.tools) {
      assert.equal(entry.annotations.readOnlyHint, true);
      assert.equal(entry.annotations.destructiveHint, false);
      assert.equal(entry.inputSchema.additionalProperties, false);
    }
    const search = listed.result.tools.find((entry) => entry.name === "search");
    assert.deepEqual(search.outputSchema.required, ["results"]);
    const fetchTool = listed.result.tools.find((entry) => entry.name === "fetch");
    assert.deepEqual(fetchTool.outputSchema.required, ["id", "title", "text", "url"]);

    client.send({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "list_meetings", arguments: { limit: 5 } } });
    const called = await client.next();
    assert.equal(called.id, 3);
    assert.equal(called.result.isError, false);
    const payload = JSON.parse(called.result.content[0].text);
    assert.equal(payload.meetings[0].title, "Weekly sync");
    assert.deepEqual(called.result.structuredContent, payload);

    client.send({
      jsonrpc: "2.0",
      id: 4,
      method: "tools/call",
      params: { name: "search", arguments: { query: "merged" } },
    });
    const found = await client.next();
    const results = JSON.parse(found.result.content[0].text);
    assert.equal(results.results[0].title, "Weekly sync");
    assert.equal(results.results[0].url, "fluidvoice://meeting/11111111");

    client.send({
      jsonrpc: "2.0",
      id: 5,
      method: "tools/call",
      params: { name: "fetch", arguments: { id: results.results[0].id } },
    });
    const fetched = await client.next();
    const document = JSON.parse(fetched.result.content[0].text);
    assert.equal(document.title, "Weekly sync");
    assert.match(document.text, /Short and clear/);
    assert.match(document.text, /merged speaker keeps the name/);
    assert.equal(fetched.result.isError, false);
  } finally {
    client.child.stdin.end();
    await new Promise((resolve) => client.child.once("exit", resolve));
  }
});

test("a tools/call before initialize is rejected", async () => {
  const client = openServer();
  try {
    client.send({ jsonrpc: "2.0", id: 1, method: "tools/list" });
    const response = await client.next();
    assert.equal(response.error.code, -32600);
  } finally {
    client.child.kill();
  }
});

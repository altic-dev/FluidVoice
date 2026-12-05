#!/usr/bin/env node
import { createInterface } from "node:readline";

import { createCliRunner } from "./cli.mjs";
import { parseHttpArgs, startHttp } from "./http.mjs";
import { createServerState, handleMessage } from "./protocol.mjs";
import { callTool } from "./tools.mjs";

const runCli = createCliRunner();
const invoke = (name, args) => callTool(name, args, { runCli });

if (process.argv.includes("--http")) {
  try {
    const { host, port } = parseHttpArgs(process.argv);
    await startHttp({
      host,
      port,
      handle: (message, state) => handleMessage(message, { callTool: invoke, state }),
    });
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exit(1);
  }
} else {
  const state = createServerState();
  const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
  let writes = Promise.resolve();
  let reads = Promise.resolve();

  const write = (message) => {
    const line = `${JSON.stringify(message)}\n`;
    const done = writes.then(
      () =>
        new Promise((resolve) => {
          if (process.stdout.write(line)) resolve();
          else process.stdout.once("drain", resolve);
        }),
    );
    writes = done;
    return done;
  };

  lines.on("line", (line) => {
    reads = reads.then(async () => {
      const trimmed = line.trim();
      if (!trimmed) return;
      let message;
      try {
        message = JSON.parse(trimmed);
      } catch {
        await write({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } });
        return;
      }
      const response = await handleMessage(message, { callTool: invoke, state });
      if (response) await write(response);
    }).catch(async (error) => {
      await write({
        jsonrpc: "2.0",
        id: null,
        error: { code: -32603, message: error instanceof Error ? error.message : String(error) },
      });
    });
  });

  lines.on("close", () => {
    reads.finally(() => process.exit(0));
  });
}

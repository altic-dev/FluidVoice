#!/usr/bin/env node
// Pack a Claude Desktop extension. An .mcpb file is a zip with manifest.json at the root.
// The server uses only Node built-ins, so the archive does not vendor node_modules.
// Claude Desktop supplies Node. See https://claude.com/docs/connectors/building/mcpb

import { spawnSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.dirname(fileURLToPath(import.meta.url));
const output = path.resolve(process.argv[2] ?? path.join(root, "dist/fluidvoice.mcpb"));
const files = [
  "manifest.json",
  "package.json",
  "README.md",
  "server/index.mjs",
  "server/cli.mjs",
  "server/tools.mjs",
  "server/protocol.mjs",
  "server/http.mjs",
];

mkdirSync(path.dirname(output), { recursive: true });

const script = `
import os, sys, zipfile
out, root, *names = sys.argv[1:]
with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    for name in names:
        archive.write(os.path.join(root, name), name)
print(out)
`;

const result = spawnSync("python3", ["-c", script, output, root, ...files], { encoding: "utf8" });
if (result.status !== 0) {
  process.stderr.write(result.stderr || "Could not write the .mcpb archive.\n");
  process.exit(result.status || 1);
}
process.stdout.write(result.stdout);

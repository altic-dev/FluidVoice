import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const pluginRoot = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const repoRoot = path.join(pluginRoot, "../..");

function readJson(file) {
  return JSON.parse(readFileSync(file, "utf8"));
}

const SEMVER = /^\d+\.\d+\.\d+$/;
const KEBAB = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const MARKET_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

test("Claude Code plugin and marketplace manifests match the documented shape", () => {
  const plugin = readJson(path.join(pluginRoot, ".claude-plugin/plugin.json"));
  const marketplace = readJson(path.join(repoRoot, ".claude-plugin/marketplace.json"));
  const mcp = readJson(path.join(pluginRoot, ".mcp.json"));

  assert.match(plugin.name, KEBAB);
  assert.match(plugin.version, SEMVER);
  assert.equal(typeof plugin.description, "string");
  assert.equal(typeof plugin.author.name, "string");
  for (const key of Object.keys(plugin)) {
    assert.ok(
      [
        "name",
        "displayName",
        "version",
        "description",
        "author",
        "homepage",
        "repository",
        "license",
        "keywords",
      ].includes(key),
      `unexpected plugin.json key ${key}`,
    );
  }

  assert.match(marketplace.name, MARKET_NAME);
  assert.equal(typeof marketplace.owner.name, "string");
  assert.equal(marketplace.plugins.length, 1);
  const entry = marketplace.plugins[0];
  assert.equal(entry.name, plugin.name);
  assert.equal(entry.source, "./plugins/fluidvoice");
  assert.equal(entry.source.includes(".."), false);
  assert.ok(existsSync(path.join(repoRoot, entry.source, ".claude-plugin/plugin.json")));

  const server = mcp.mcpServers.meetings;
  assert.equal(server.command, "node");
  assert.deepEqual(server.args, ["${CLAUDE_PLUGIN_ROOT}/server/index.mjs"]);
  assert.equal(server.url, undefined);
});

test("Claude Desktop manifest has the MCPB 0.3 fields and points at the server", () => {
  const manifest = readJson(path.join(pluginRoot, "manifest.json"));
  for (const key of ["manifest_version", "name", "version", "description", "author", "server"]) {
    assert.ok(manifest[key], `missing ${key}`);
  }
  assert.equal(manifest.manifest_version, "0.3");
  assert.match(manifest.version, SEMVER);
  assert.equal(typeof manifest.author.name, "string");
  assert.equal(manifest.server.type, "node");
  assert.equal(manifest.server.entry_point, "server/index.mjs");
  assert.ok(existsSync(path.join(pluginRoot, manifest.server.entry_point)));
  assert.deepEqual(manifest.server.mcp_config.args, ["${__dirname}/server/index.mjs"]);
  assert.equal(manifest.server.mcp_config.command, "node");
  assert.equal(manifest.server.mcp_config.env.FLUIDVOICE_BIN, "${user_config.fluidvoice_path}");
  assert.equal(manifest.user_config.fluidvoice_path.type, "file");
  assert.equal(manifest.user_config.fluidvoice_path.required, false);
  assert.deepEqual(manifest.compatibility.platforms, ["darwin"]);
  assert.ok(manifest.tools.length >= 7);
  assert.ok(manifest.tools.every((entry) => entry.name && entry.description));
  const declared = new Set(manifest.tools.map((entry) => entry.name));
  for (const name of ["list_meetings", "get_meeting", "search_transcripts", "search", "fetch"]) {
    assert.ok(declared.has(name), name);
  }
});

test("the server source does not open an outbound network client", () => {
  const files = readdirSync(path.join(pluginRoot, "server")).filter((name) => name.endsWith(".mjs"));
  const banned = ["node:https", "https.request", "http.request", "fetch(", "node:dns", "net.connect"];
  for (const name of files) {
    const source = readFileSync(path.join(pluginRoot, "server", name), "utf8");
    for (const token of banned) {
      assert.equal(source.includes(token), false, `${name} contains ${token}`);
    }
  }
});

test("build-mcpb packs the manifest and server into a zip", () => {
  const directory = mkdtempSync(path.join(tmpdir(), "fluidvoice-mcpb-"));
  const output = path.join(directory, "fluidvoice.mcpb");
  const built = spawnSync(process.execPath, [path.join(pluginRoot, "build-mcpb.mjs"), output], {
    cwd: pluginRoot,
    encoding: "utf8",
  });
  assert.equal(built.status, 0, built.stderr);
  const checked = spawnSync(
    "python3",
    [
      "-c",
      "import json,sys,zipfile; z=zipfile.ZipFile(sys.argv[1]); names=set(z.namelist()); need={'manifest.json','server/index.mjs','server/tools.mjs','server/cli.mjs','server/protocol.mjs','server/http.mjs'}; missing=sorted(need-names); assert not missing, missing; json.loads(z.read('manifest.json'))",
      output,
    ],
    { encoding: "utf8" },
  );
  assert.equal(checked.status, 0, checked.stderr);
  rmSync(directory, { recursive: true, force: true });
});

import assert from "node:assert/strict";
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { installMessage, parseSearch, parseSummary, resolveBinary, runFluidVoice } from "../server/cli.mjs";
import { TOOLS, callTool } from "../server/tools.mjs";

const fixture = path.join(path.dirname(fileURLToPath(import.meta.url)), "fixture-cli.mjs");

function tool(name) {
  return TOOLS.find((entry) => entry.name === name);
}

function ok(result) {
  assert.equal(result.isError, false, result.content?.[0]?.text);
  return JSON.parse(result.content[0].text);
}

const shown = {
  id: "11111111-2222-4333-8444-555555555555",
  title: "Weekly sync",
  startedAt: "2026-10-01T15:00:00Z",
  durationSeconds: 1800,
  languageCode: "en",
  speakers: ["Priya", "Sam"],
  summaries: ["executive"],
  outdatedSummaries: [],
  hasNotes: true,
  notes: "- [x] Ship it",
  turns: [
    { startSeconds: 0, endSeconds: 5, speaker: "Priya", text: "first words" },
    { startSeconds: 20, endSeconds: 28, speaker: "Priya", text: "merged speaker keeps the name" },
    { startSeconds: 30, endSeconds: 36, speaker: "Unknown speaker", text: "two people at once" },
  ],
};

const summaryStdout = `Title: Weekly sync
Id: 11111111-2222-4333-8444-555555555555
Date: 2026-10-01 15:00
Length: 30 min
Speakers: Priya, Sam
----------
Style: executive
Written by: Qwen3.5 9B
Saved: 2026-10-01 16:00

## Overview
Short and clear.
`;

test("search and summary parsers read the fluidvoice text format", () => {
  const meetings = parseSearch(`11111111  2026-10-01 15:00  Weekly sync
  [00:20] Priya: merged speaker keeps the name

22222222  2026-10-02 09:00  Budget review
  [01:02:03] Sam: the budget review is next
`);
  assert.equal(meetings.length, 2);
  assert.deepEqual(meetings[0].matches[0], {
    timestamp: "00:20",
    speaker: "Priya",
    text: "merged speaker keeps the name",
  });
  assert.deepEqual(parseSearch('No transcript mentions "zebra".\n'), []);

  const summary = parseSummary(`${summaryStdout.trimEnd()}\n\n==========\n\nStyle: actions\n\nShip the build.`);
  assert.equal(summary.summaries[0].style, "executive");
  assert.equal(summary.summaries[0].modelName, "Qwen3.5 9B");
  assert.equal(summary.summaries[0].outdated, false);
  assert.equal(summary.summaries[0].text, "## Overview\nShort and clear.");
  assert.equal(summary.summaries[1].style, "actions");
  assert.equal(summary.summaries[1].text, "Ship the build.");

  const outdated = parseSummary(`Title: Weekly sync
Id: abc
Date: 2026-10-01 15:00
Length: 30 min
Speakers: Priya
----------
Style: executive
Written by: Qwen3.5 9B
Outdated: the meeting changed after this summary was written. Regenerate it in FluidVoice if needed.

Current.`);
  assert.equal(outdated.summaries[0].outdated, true);
  assert.equal(outdated.summaries[0].text, "Current.");
});

test("list_meetings calls fluidvoice list --json and caps the limit", async () => {
  const calls = [];
  const runCli = async (args) => {
    calls.push(args);
    return { code: 0, stdout: JSON.stringify([shown]), stderr: "" };
  };
  const listed = ok(await callTool("list_meetings", { since: "7d" }, { runCli }));
  assert.equal(listed.meetings[0].title, "Weekly sync");
  assert.deepEqual(calls[0], ["meet", "list", "--json", "--limit", "20", "--since", "7d"]);

  calls.length = 0;
  const maximum = tool("list_meetings").inputSchema.properties.limit.maximum;
  ok(await callTool("list_meetings", { limit: maximum + 50 }, { runCli }));
  assert.equal(calls[0][4], String(maximum));

  calls.length = 0;
  const bad = await callTool("list_meetings", { since: "yesterday" }, { runCli });
  assert.equal(bad.isError, true);
  assert.match(bad.content[0].text, /7d/);
  assert.equal(calls.length, 0);
});

test("get_meeting pages turns, keeps notes, and reads a saved summary", async () => {
  const calls = [];
  const many = {
    ...shown,
    turns: Array.from({ length: 5 }, (_, index) => ({
      startSeconds: index,
      endSeconds: index + 1,
      speaker: "Priya",
      text: `turn ${index}`,
    })),
  };
  const runCli = async (args) => {
    calls.push(args);
    if (args[1] === "summary") return { code: 0, stdout: summaryStdout, stderr: "" };
    return { code: 0, stdout: JSON.stringify(many), stderr: "" };
  };
  const page = ok(await callTool("get_meeting", { id: "11111111", limit: 2 }, { runCli }));
  assert.equal(page.notes, "- [x] Ship it");
  assert.equal(page.turns.length, 2);
  assert.equal(page.turnCount, 5);
  assert.equal(page.truncated, true);
  assert.equal(page.nextOffset, 2);
  assert.equal(page.savedSummaries[0].text, "## Overview\nShort and clear.");
  assert.deepEqual(calls[0].slice(0, 4), ["meet", "show", "11111111", "--json"]);
  assert.deepEqual(calls[1], ["meet", "summary", shown.id]);

  const next = ok(await callTool("get_meeting", { id: shown.id, limit: 2, offset: 2, includeSummary: false }, { runCli }));
  assert.equal(next.turns[0].text, "turn 2");
  assert.equal(next.savedSummaries.length, 0);
  assert.equal(calls.at(-1)[1], "show");

  ok(await callTool("get_meeting", { id: "latest", from: "0:15", to: "0:25", includeSummary: false }, { runCli }));
  assert.deepEqual(calls.at(-1), ["meet", "show", "latest", "--json", "--from", "0:15", "--to", "0:25"]);
});

test("a long transcript is shortened and a missing summary is not an error", async () => {
  const runCli = async (args) => {
    if (args[1] === "summary") {
      return { code: 1, stdout: "", stderr: "No saved summary for this meeting.\n" };
    }
    return {
      code: 0,
      stdout: JSON.stringify({
        ...shown,
        turns: [{ startSeconds: 1, endSeconds: 2, speaker: "Priya", text: "x".repeat(5_000) }],
      }),
      stderr: "",
    };
  };
  const meeting = ok(await callTool("get_meeting", { id: "latest" }, { runCli }));
  assert.equal(meeting.savedSummaries.length, 0);
  assert.equal(meeting.summaryError, undefined);
  assert.equal(meeting.truncated, true);
  assert.ok(meeting.turns[0].text.length <= 2_001);
  assert.ok(meeting.turns[0].text.endsWith("…"));
});

test("search keeps a dashed query behind -- and fetch returns the ChatGPT document", async () => {
  const calls = [];
  const runCli = async (args) => {
    calls.push(args);
    if (args[1] === "search") {
      assert.ok(args.indexOf("--") >= 0);
      assert.ok(args.indexOf("--") < args.indexOf("--force"));
      return {
        code: 0,
        stdout: "11111111  2026-10-01 15:00  Weekly sync\n  [00:20] Priya: --force is literal\n",
        stderr: "",
      };
    }
    if (args[1] === "summary") return { code: 0, stdout: summaryStdout, stderr: "" };
    return { code: 0, stdout: JSON.stringify(shown), stderr: "" };
  };

  const found = ok(await callTool("search_transcripts", { query: "--force", since: "24h" }, { runCli }));
  assert.equal(found.meetings[0].matches[0].text, "--force is literal");
  assert.deepEqual(calls[0].slice(-2), ["--", "--force"]);

  const results = ok(await callTool("search", { query: "--force" }, { runCli }));
  assert.deepEqual(Object.keys(results), ["results"]);
  assert.equal(results.results[0].id, "11111111");
  assert.equal(results.results[0].title, "Weekly sync");
  assert.equal(results.results[0].url, "fluidvoice://meeting/11111111");

  const document = ok(await callTool("fetch", { id: "11111111" }, { runCli }));
  assert.equal(document.id, shown.id);
  assert.match(document.text, /Ship it/);
  assert.match(document.text, /\[00:20\] Priya: merged speaker keeps the name/);
  assert.equal(document.url, `fluidvoice://meeting/${shown.id}`);
  assert.equal(document.metadata.source, "fluidvoice");
  for (const value of Object.values(document.metadata)) assert.equal(typeof value, "string");
});

test("access failures and a missing command are errors and do not invent data", async () => {
  const denied = await callTool("get_meeting", { id: "latest" }, {
    runCli: async () => ({
      code: 2,
      stdout: "",
      stderr: "FluidVoice is not sharing meetings with any agent yet.",
    }),
  });
  assert.equal(denied.isError, true);
  assert.match(denied.content[0].text, /not sharing meetings/);
  assert.equal(denied.structuredContent, undefined);

  const missing = await callTool("status", {}, {
    runCli: async () => {
      throw new Error(installMessage());
    },
  });
  assert.equal(missing.isError, true);
  assert.match(missing.content[0].text, /No meeting data was read/);
  assert.match(missing.content[0].text, /Contents\/Helpers\/fluidvoice/);
});

test("resolveBinary honors FLUIDVOICE_BIN and does not treat a blank value as a path", () => {
  const directory = mkdtempSync(path.join(tmpdir(), "fluidvoice-bin-"));
  try {
    const binary = path.join(directory, "fluidvoice");
    writeFileSync(binary, "#!/bin/sh\nexit 0\n");
    chmodSync(binary, 0o755);
    assert.equal(resolveBinary({ FLUIDVOICE_BIN: binary, PATH: "", HOME: directory }), binary);
    assert.equal(resolveBinary({ FLUIDVOICE_BIN: "  ", PATH: directory, HOME: "/missing" }), binary);
    assert.equal(
      resolveBinary({ FLUIDVOICE_BIN: "${user_config.fluidvoice_path}", PATH: directory, HOME: "/missing" }),
      binary,
    );
    assert.throws(() => resolveBinary({ FLUIDVOICE_BIN: path.join(directory, "missing"), PATH: directory }), /No meeting data was read/);
    assert.throws(() => resolveBinary({ PATH: "", HOME: directory }), /No meeting data was read/);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});

test("runFluidVoice reads fixture output without a shell", async () => {
  chmodSync(fixture, 0o755);
  const result = await runFluidVoice(fixture, ["meet", "search", "--limit", "5", "--", "merged"]);
  assert.equal(result.code, 0);
  const meetings = parseSearch(result.stdout);
  assert.equal(meetings[0].title, "Weekly sync");
  const refused = await runFluidVoice(fixture, ["meet", "search", "merged"], {
    timeoutMs: 5_000,
  });
  assert.equal(refused.code, 1);
});

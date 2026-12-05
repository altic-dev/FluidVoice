#!/usr/bin/env node
// Stand-in for the installed `fluidvoice` command. Prints the same JSON and text shapes
// the real command writes, so the MCP server can be exercised without the macOS app.

const meeting = {
  id: "11111111-2222-4333-8444-555555555555",
  title: "Weekly sync",
  startedAt: "2026-10-01T15:00:00Z",
  durationSeconds: 1800,
  languageCode: "en",
  speakers: ["Priya", "Sam"],
  summaries: ["executive"],
  outdatedSummaries: [],
  hasNotes: true,
};

const turns = [
  { startSeconds: 0, endSeconds: 5, speaker: "Priya", text: "first words" },
  { startSeconds: 20, endSeconds: 28, speaker: "Priya", text: "merged speaker keeps the name" },
  { startSeconds: 30, endSeconds: 36, speaker: "Unknown speaker", text: "two people at once" },
];

const summaryText = `Title: Weekly sync
Id: 11111111-2222-4333-8444-555555555555
Date: 2026-10-01 15:00
Length: 30 min
Speakers: Priya, Sam
----------
Style: executive
Written by: Qwen3.5 9B
Saved: 2026-10-01 16:00

## Overview
Short and clear.`;

function finish(text, code = 0) {
  const stream = code === 0 ? process.stdout : process.stderr;
  stream.write(text.endsWith("\n") ? text : `${text}\n`);
  process.exit(code);
}

function json(value) {
  finish(JSON.stringify(value, null, 2));
}

const args = process.argv.slice(2);
if (process.env.FIXTURE_ACCESS === "off" && args[0] === "meet") {
  finish(
    "FluidVoice is not sharing meetings with any agent yet. In FluidVoice, open FluidMeet settings > Integrations and add your agent.",
    2,
  );
}

if (args[0] === "status" && args[1] === "--json") {
  json({ access: true, meetings: 1 });
}

if (args[0] === "meet" && args[1] === "list" && args.includes("--json")) {
  json([meeting]);
}

if (args[0] === "meet" && args[1] === "show" && args.includes("--json")) {
  json({ ...meeting, notes: "- [x] Ship it", turns });
}

if (args[0] === "meet" && args[1] === "summary") {
  finish(summaryText);
}

if (args[0] === "meet" && args[1] === "search") {
  const separator = args.indexOf("--");
  if (separator < 0) finish("search text was not separated from options", 1);
  const query = args.slice(separator + 1).join(" ");
  if (query === "zebra") finish(`No transcript mentions "${query}".`);
  finish(`11111111  2026-10-01 15:00  Weekly sync
  [00:20] Priya: merged speaker keeps the name`);
}

finish(`fixture fluidvoice does not implement: ${args.join(" ")}`, 1);

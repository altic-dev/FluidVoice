import { spawn } from "node:child_process";
import { accessSync, constants, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";

/** Thrown when fluidvoice output is not the text or JSON this server knows how to read. */
export class CliContractError extends Error {
  constructor(message) {
    super(message);
    this.name = "CliContractError";
  }
}

export const CLI_TIMEOUT_MS = 60_000;
export const CLI_MAX_BYTES = 8_000_000;

export function installMessage() {
  return [
    "FluidVoice CLI is not installed or not executable.",
    "Install FluidVoice for Mac, then link the bundled command:",
    '  mkdir -p "$HOME/.local/bin"',
    '  ln -s "/Applications/FluidVoice.app/Contents/Helpers/fluidvoice" "$HOME/.local/bin/fluidvoice"',
    "Or set FLUIDVOICE_BIN to that executable.",
    "No meeting data was read.",
  ].join("\n");
}

function isExecutable(file) {
  try {
    if (!statSync(file).isFile()) return false;
    accessSync(file, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

/**
 * The fluidvoice binary to spawn. An explicit FLUIDVOICE_BIN is used as-is so a test
 * fixture cannot fall through to a real install. A blank value means "not set".
 */
export function resolveBinary(env = process.env) {
  const requested = env.FLUIDVOICE_BIN;
  // Claude Desktop substitutes an empty optional file picker with the template, or with "".
  if (requested != null && requested.trim() !== "" && !requested.includes("${")) {
    if (!isExecutable(requested)) {
      throw new CliContractError(
        `FLUIDVOICE_BIN is set to "${requested}" but that file is not an executable.\n${installMessage()}`,
      );
    }
    return requested;
  }

  const pathEntries = (env.PATH ?? "").split(path.delimiter).filter(Boolean);
  for (const directory of pathEntries) {
    const candidate = path.join(directory, "fluidvoice");
    if (isExecutable(candidate)) return candidate;
  }

  const home = env.HOME || os.homedir();
  const bundled = [
    "/Applications/FluidVoice.app/Contents/Helpers/fluidvoice",
    path.join(home, "Applications/FluidVoice.app/Contents/Helpers/fluidvoice"),
    path.join(home, ".local/bin/fluidvoice"),
  ];
  for (const candidate of bundled) {
    if (isExecutable(candidate)) return candidate;
  }
  throw new CliContractError(installMessage());
}

/** Spawn fluidvoice with an argument list. No shell, so a search string cannot become a command. */
export function runFluidVoice(binary, args, { timeoutMs = CLI_TIMEOUT_MS, maxBytes = CLI_MAX_BYTES } = {}) {
  return new Promise((resolve) => {
    const child = spawn(binary, args, { stdio: ["ignore", "pipe", "pipe"] });
    const stdout = [];
    const stderr = [];
    let outBytes = 0;
    let errBytes = 0;
    let settled = false;

    const finish = (value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(value);
    };

    const timer = setTimeout(() => {
      child.kill("SIGKILL");
      finish({
        code: 124,
        stdout: "",
        stderr: "fluidvoice did not answer within 60 seconds. No further meeting data was read.",
      });
    }, timeoutMs);

    const collect = (chunks, chunk, received, onOverflow) => {
      const next = received + chunk.length;
      if (next > maxBytes) {
        child.kill("SIGKILL");
        onOverflow();
        return received;
      }
      chunks.push(chunk);
      return next;
    };

    child.stdout.on("data", (chunk) => {
      outBytes = collect(stdout, chunk, outBytes, () => {
        finish({
          code: 1,
          stdout: "",
          stderr: "fluidvoice output exceeded the size cap. Narrow the request with from, to, or a smaller limit.",
        });
      });
    });
    child.stderr.on("data", (chunk) => {
      errBytes = collect(stderr, chunk, errBytes, () => {
        finish({
          code: 1,
          stdout: "",
          stderr: "fluidvoice error output exceeded the size cap.",
        });
      });
    });
    child.on("error", (error) => {
      const message = error.code === "ENOENT" ? installMessage() : error.message;
      finish({ code: 127, stdout: "", stderr: message });
    });
    child.on("close", (code) => {
      finish({
        code: code ?? 1,
        stdout: Buffer.concat(stdout).toString("utf8"),
        stderr: Buffer.concat(stderr).toString("utf8"),
      });
    });
  });
}

export function createCliRunner(env = process.env) {
  let binary;
  return async (args) => {
    if (!binary) binary = resolveBinary(env);
    return runFluidVoice(binary, args);
  };
}

function stripFinalNewline(stdout) {
  return stdout.endsWith("\n") ? stdout.slice(0, -1) : stdout;
}

export function parseCliJson(stdout, what) {
  try {
    return JSON.parse(stdout);
  } catch {
    throw new CliContractError(`fluidvoice ${what} did not return JSON.`);
  }
}

/**
 * `meet search` has no --json. The text format is written in FluidServeCommand.meet search:
 * an id-prefix header line, then hit lines indented by two spaces, blank line between meetings.
 */
export function parseSearch(stdout) {
  const text = stripFinalNewline(stdout);
  if (text === "" || text.startsWith("No transcript mentions ")) return [];

  const meetings = [];
  let current = null;
  for (const line of text.split("\n")) {
    if (line === "") continue;
    const header = line.match(/^([0-9A-Fa-f]{8})  (\d{4}-\d{2}-\d{2} \d{2}:\d{2})  (.*)$/);
    if (header) {
      current = { id: header[1], startedAt: header[2], title: header[3], matches: [] };
      meetings.push(current);
      continue;
    }
    const hit = line.match(/^ {2}\[([^\]]+)\] ([^:]+): (.*)$/);
    if (hit && current) {
      current.matches.push({ timestamp: hit[1], speaker: hit[2], text: hit[3] });
      continue;
    }
    throw new CliContractError("fluidvoice search output was not in the expected format.");
  }
  if (meetings.some((meeting) => meeting.matches.length === 0)) {
    throw new CliContractError("fluidvoice search output was not in the expected format.");
  }
  return meetings;
}

/**
 * `meet summary` has no --json. The text format is FluidServeMeetings.header, a dashed rule,
 * then one or more "Style:" blocks separated by a line of equals signs.
 */
export function parseSummary(stdout) {
  const text = stripFinalNewline(stdout);
  const rule = "\n----------\n";
  const splitAt = text.indexOf(rule);
  if (splitAt < 0) {
    throw new CliContractError("fluidvoice summary output was not in the expected format.");
  }
  const header = {};
  for (const line of text.slice(0, splitAt).split("\n")) {
    const separator = line.indexOf(": ");
    if (separator <= 0) continue;
    header[line.slice(0, separator)] = line.slice(separator + 2);
  }
  const body = text.slice(splitAt + rule.length);
  const blocks = body === "" ? [] : body.split("\n\n==========\n\n");
  const summaries = blocks.map(parseSummaryBlock).filter((summary) => summary.style);
  if (summaries.length === 0) {
    throw new CliContractError("fluidvoice summary output was not in the expected format.");
  }
  return {
    id: header.Id ?? null,
    title: header.Title ?? null,
    date: header.Date ?? null,
    length: header.Length ?? null,
    speakers: header.Speakers ?? null,
    summaries,
  };
}

function parseSummaryBlock(block) {
  const lines = block.split("\n");
  const summary = {
    style: null,
    modelName: null,
    saved: null,
    outdated: false,
    outdatedReason: null,
    text: "",
  };
  let index = 0;
  const take = (prefix) => {
    if (!lines[index]?.startsWith(prefix)) return null;
    const value = lines[index].slice(prefix.length);
    index += 1;
    return value;
  };
  summary.style = take("Style: ");
  summary.modelName = take("Written by: ");
  summary.saved = take("Saved: ");
  const outdated = take("Outdated: ");
  if (outdated != null) {
    summary.outdated = true;
    summary.outdatedReason = outdated;
  }
  if (lines[index] === "") index += 1;
  summary.text = lines.slice(index).join("\n");
  return summary;
}

export function meetingUrl(id) {
  return `fluidvoice://meeting/${id}`;
}

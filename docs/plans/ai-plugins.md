# AI plugins for FluidVoice meetings

Investigation of the `fluidvoice` command and of how Claude and ChatGPT install local MCP servers, and the plan this branch implements. Docs were fetched on 2026-12-05. This environment is Linux and has no Swift toolchain, so nothing here was verified against a built Mac app.

## What the CLI is

`fluidvoice` is a Mac executable target (`Fluid.xcodeproj`, product `fluidvoice`, sources in `Sources/FluidVoiceCLI` plus `Sources/Fluid/Services/FluidServe`). The app ships it at:

`FluidVoice.app/Contents/Helpers/fluidvoice`

A symlink `fv-serve` next to it keeps older skills working. The README tells people to link that binary into `~/.local/bin/fluidvoice`. Homebrew (`brew install --cask fluidvoice`) and the GitHub release install the app; they do not put the command on `PATH` by themselves.

The process is one-shot. `Sources/FluidVoiceCLI/main.swift` resolves its own executable path (not `argv[0]`, so a PATH name cannot pick a different app), reads the enclosing app's bundle id from `Contents/Info.plist`, and calls `FluidServeCommand.run`. There is no daemon and no socket. The app can be closed.

### Where the data lives

Finished meetings are files, not a database connection and not the in-app local HTTP API:

- Root: `~/Library/Application Support/FluidVoice/Meetings/`
- One directory per meeting, with `session.json`
- Saved summaries: `manual-summary-<style>.json` in that directory

`FluidServeMeetings` decodes only the fields it prints. It skips meetings that are still recording and meetings with no transcript turns. Echo segments are dropped. It never writes.

Sharing is a preference, `FluidServeMeetingAccessEnabled`, read with `CFPreferencesCopyAppValue` for the app's bundle id (`com.FluidApp.app` for release). Only an explicit true allows `meet` commands. `false` is off. A missing or unreadable value is unknown, not off. `status` reports that; `meet` commands exit 2 and print nothing from the meetings. The plugin does not bypass this switch and does not read the meeting directory itself.

### Commands

The usage string in `FluidServeCommand` is the whole surface:

| Command | Read? | JSON today? | Exit |
| --- | --- | --- | --- |
| `meet list [--since 7d\|24h\|YYYY-MM-DD] [--limit N] [--json]` | yes | `--json` is a pretty-printed array of id, title, startedAt, durationSeconds, languageCode, speakers, summary style names, outdated styles, hasNotes | 0, or 1 on a bad flag |
| `meet show <id\|latest> [--from MM:SS] [--to MM:SS] [--json]` | yes | `--json` adds `notes` and `turns` (`startSeconds`, `endSeconds`, `speaker`, `text`) | 0, or 1 when the id is missing or the range is backwards |
| `meet summary <id\|latest> [--style NAME]` | yes | no JSON. Header, then `Style` / `Written by` / `Saved` / `Outdated` blocks | 0, or 1 when nothing is saved |
| `meet search [--since] [--limit N] [--] text` | yes | no JSON. Eight-character id, date, title, then indented `[timestamp] speaker: text` lines | 0 even when nothing matches |
| `status [--json]` | yes | `{"access": true\|false\|null, "meetings": N}` | 0 |
| `skill` | no meeting data | prints the `fluidmeet` skill markdown | 0 |
| `help`, `--help`, `-h`, no arguments | usage | no | 0 |

There is no dictation-history command, no dictionary command, no settings command, and no stats command. An id is a UUID or a unique prefix. `latest` is the newest finished meeting. `--limit` defaults to 20 for list and 30 for search. Search treats the positional words as one phrase, and `--` is how a query may start with a dash.

`FluidServeSkillInstaller` writes that skill to `~/.claude/skills/fluidmeet/SKILL.md` and `~/.codex/skills/fluidmeet/SKILL.md` from FluidMeet settings → Integrations. That teaches the agent to shell out to `fluidvoice`. It is not an MCP server.

### Local HTTP API, not used here

While the app is running and `LocalAPIEnabled` is on, Hummingbird listens on `127.0.0.1` port `47733` (`LocalAPI.defaultPort`). GET routes:

- `/v1/health`
- `/v1/history` (dictation history from `TranscriptionHistoryStore`)
- `/v1/meetings`
- `/v1/meetings/transcript?id=&format=json|text|markdown`
- `/v1/meetings/live`
- `/v1/dictionary/replacements`
- `/v1/dictionary/custom-words`

POST routes write the dictionary or run transcription. The API is off unless the user enables it, and it requires the app process. v1 of the plugin does not call it. The CLI already enforces the sharing preference and works with the app closed. Calling the API would be a second data path.

## What each client can install for a local-only app

### Claude Desktop — `.mcpb`

Source: [Build a desktop extension with MCPB](https://claude.com/docs/connectors/building/mcpb), and the [MCPB manifest spec](https://github.com/modelcontextprotocol/mcpb/blob/main/MANIFEST.md) (manifest version `0.3`, dated 2025-12-02 in that file).

An `.mcpb` is a zip with `manifest.json` at the root. Claude Desktop unpacks it and runs a local **stdio** server. Node is the recommended runtime because Desktop ships Node. Required manifest fields are `manifest_version`, `name`, `version`, `description`, `author.name`, and `server` (`type` plus `entry_point`). `mcp_config` is how Desktop builds the stdio command. `${__dirname}` is the unpacked directory. `${user_config.KEY}` is a value the user typed in the generated settings UI.

This is the fit for FluidVoice: local process, no OAuth, no cloud. Users install by double-click, by dropping the file on the window, or via **Settings → Extensions → Advanced settings → Install Extension…**. The Desktop extension directory no longer accepts `.mcpb` submissions. A directory listing would be a remote connector or a plugin, which is a different distribution path.

The manifest here is `plugins/fluidvoice/manifest.json`. `node build-mcpb.mjs` writes the zip. There is no `node_modules` to vendor; the server uses Node's standard library. `compatibility.platforms` is `darwin` only.

### Claude Code — plugin plus marketplace

Sources: [Create a plugin](https://code.claude.com/docs/en/plugins/create), [components](https://code.claude.com/docs/en/plugins/components), [plugin manifest](https://code.claude.com/docs/en/plugins/manifest-reference), [create a marketplace](https://code.claude.com/docs/en/plugins/create-marketplace).

A plugin root holds `.claude-plugin/plugin.json` (only `name` is required; only that file belongs in `.claude-plugin/`) and `.mcp.json` at the plugin root:

```json
{ "mcpServers": { "meetings": { "command": "node", "args": ["${CLAUDE_PLUGIN_ROOT}/server/index.mjs"] } } }
```

That is a local stdio server. Claude Code does not accept a remote URL for this plugin, and this plugin does not declare one.

A marketplace is `.claude-plugin/marketplace.json` at the marketplace root, with required `name`, `owner`, and `plugins[]` (`name` plus `source`). A relative source is resolved from the marketplace root and must not contain `..`. The entry name and `plugin.json` `name` are both `fluidvoice`, so the install id is `fluidvoice@fluidvoice`.

`claude plugin marketplace add altic-dev/FluidVoice` clones the GitHub repo's default branch and reads that marketplace file. The same command inside a session is `/plugin marketplace add altic-dev/FluidVoice`. Until this branch is on the default branch, add the checkout with `claude plugin marketplace add .` or load `claude --plugin-dir plugins/fluidvoice`.

### ChatGPT — not a local install

Sources: [Add custom MCP server](https://developers.openai.com/api/docs/guides/custom-mcp-server), [Building MCP servers](https://developers.openai.com/api/docs/mcp), [Secure MCP Tunnel](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels), [Connect and test your plugin](https://developers.openai.com/plugins/deploy/connect-chatgpt).

ChatGPT on the web adds a custom MCP server from **Plugins → Add custom MCP server**. The documented connection is a **Server URL** or a **Secure MCP Tunnel**. Supported transports named on that page are **SSE and streaming HTTP**, not stdio. The page does not mention a Developer mode toggle. Authentication can be OAuth, none, or mixed. Tools without `readOnlyHint` are treated as writes.

A Server URL has to be reachable by OpenAI's cloud. A public plugin submission requires a stable public HTTPS endpoint. `localhost` is not that.

Secure MCP Tunnel is the documented way to keep the MCP process private: `tunnel-client` on the Mac opens an outbound HTTPS connection, long-polls OpenAI, and forwards each JSON-RPC call to a **stdio command or an HTTP URL** it can reach. ChatGPT then receives the tool result. For FluidVoice that means meeting text is sent to ChatGPT when a tool runs. The tunnel is not a local-only chat, and it is not a substitute for a public URL if the goal is a listed plugin.

Deep research and company knowledge look for two read-only tools, `search` and `fetch`. `search` takes `query` and returns `{ results: [{ id, title, url }] }`. `fetch` takes `id` and returns `{ id, title, text, url, metadata? }`. Both should be returned as `structuredContent` and as the same JSON in a text content block. A custom MCP plugin does not require these tools; they are still implemented so a tunneled server can serve those products. Citation metadata is created only when `url` is a non-empty string. Meetings have no web URL, so the server uses `fluidvoice://meeting/<id>` and does not invent an `https` link.

The Apps SDK is MCP plus optional UI, tested through the same custom-MCP setup (public HTTPS or a tunnel). It does not define a local package format for an on-device database. This branch does not ship an Apps SDK UI or a public endpoint.

The server can listen with `node server/index.mjs --http` on `127.0.0.1:8765/mcp` (streamable HTTP: `POST` JSON-RPC, JSON or a one-event SSE response, `Mcp-Session-Id`, `GET` rejected). Any other bind address is refused. That listener exists so `tunnel-client --mcp-server-url http://127.0.0.1:8765/mcp` has something to forward to. It is not reachable by ChatGPT on its own.

## What v1 exposes

One Node server, `plugins/fluidvoice/server`, is the only MCP implementation. Claude Desktop, Claude Code, and a tunnel all run it. Handlers shell out to `fluidvoice` with an argument array and no shell. `FLUIDVOICE_BIN` overrides discovery; otherwise the server looks on `PATH`, then in `/Applications/FluidVoice.app` and `~/Applications`, then `~/.local/bin`.

`meet list` and `meet show` are called with `--json`. `meet search` and `meet summary` are parsed from the text format above, because the shipping command has no `--json` for them. A missing or non-executable command returns an install hint and the words "No meeting data was read." Access errors from the command are returned as tool errors. There are no write or delete tools.

`get_meeting` pages turns (`limit` default 40, max 100, `offset` / `nextOffset`), caps each turn at 2,000 characters, and caps a response around 24,000 characters. `search` dedupes matches into one result per meeting. `fetch` builds one document from notes, saved summaries, and the first page of turns.

## Not in this branch

- A Settings row that installs the extension. FluidMeet → Integrations already installs the `fluidmeet` skill for Claude Code and Codex. Buttons for "Install for Claude Desktop" and "Copy Claude Code command" would be SwiftUI and cannot be checked on this Linux machine. The commands live in `plugins/fluidvoice/README.md` instead.
- `--json` on `meet search` and `meet summary`. Worth adding in the Swift command so the plugin can stop parsing text. Not added here, because this machine cannot compile or run the Mac tests.
- Dictation history, dictionary, and live meeting captions. Those are on the local HTTP API, which is a different consent and lifecycle story.
- A public ChatGPT connector or an Apps SDK submission.

## How this was checked

`node --test` in `plugins/fluidvoice` runs the tool handlers against fixture command output, checks the manifest fields the docs require, packs an `.mcpb` and opens the zip, and drives a real stdio process through `initialize`, `tools/list`, and `tools/call`. A loopback HTTP test does the same for `initialize` and `tools/call`. None of that starts the Mac app.

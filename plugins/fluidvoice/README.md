# FluidVoice for Claude and ChatGPT

Read-only access to FluidVoice meetings on this Mac. The server speaks [MCP](https://modelcontextprotocol.io) over stdio and, if you ask it to, over loopback HTTP. Every tool runs the installed `fluidvoice` command. It does not open meeting files itself, does not write or delete anything, and does not make network calls.

Meeting sharing has to be on. In FluidVoice, open **FluidMeet settings → Integrations** and add an agent (or copy the instructions). Check with:

```bash
fluidvoice status
```

The command is bundled at `/Applications/FluidVoice.app/Contents/Helpers/fluidvoice`. To put it on `PATH`:

```bash
mkdir -p "$HOME/.local/bin"
ln -s "/Applications/FluidVoice.app/Contents/Helpers/fluidvoice" "$HOME/.local/bin/fluidvoice"
```

If the app lives somewhere else, set `FLUIDVOICE_BIN` to that executable. Claude Desktop can also take the path in the extension's **fluidvoice command** setting.

## Tools

| Tool | `fluidvoice` command | What it returns |
| --- | --- | --- |
| `status` | `status --json` | Whether sharing is on, and how many finished meetings there are |
| `list_meetings` | `meet list --json` | Newest finished meetings. `since` is `7d`, `24h`, or `2026-10-01` |
| `get_meeting` | `meet show --json`, then `meet summary` | Notes, saved summaries, and one page of transcript turns |
| `get_summary` | `meet summary` | Summaries already saved in FluidVoice |
| `search_transcripts` | `meet search` | Matching lines, grouped by meeting |
| `search` | `meet search` | `{ results: [{ id, title, url }] }` for ChatGPT deep research |
| `fetch` | `meet show` and `meet summary` | `{ id, title, text, url, metadata }` for ChatGPT deep research |

`search` and `fetch` use `fluidvoice://meeting/<id>` as the URL. That is a local identifier, not a web page. ChatGPT only builds a citation when `url` is a non-empty string, and it may not treat this scheme as a link you can open.

Dictation history, the custom dictionary, and settings are not in this plugin. The `fluidvoice` command does not read them. See [the plan](../../docs/plans/ai-plugins.md).

Long transcripts are paged. `get_meeting` returns at most 100 turns and caps each turn at 2,000 characters. When `truncated` is true and `nextOffset` is set, call it again with that offset. `from` and `to` (`12:30`) limit which turns the command returns.

## Claude Desktop

Claude Desktop installs a local stdio server from an `.mcpb` file (a zip with `manifest.json`). Node is included with Claude Desktop, and this bundle has no `node_modules`. Desktop extension listings in Anthropic's directory no longer accept `.mcpb` uploads; install the file yourself.

From this directory, on a machine with Node 18+ and Python 3:

```bash
node build-mcpb.mjs
```

That writes `dist/fluidvoice.mcpb`. Install it in any of these ways:

- Double-click the file
- Drag it into the Claude Desktop window
- Claude Desktop → **Settings → Extensions → Advanced settings → Install Extension…**

The extension declares `darwin` only, because the meetings and the `fluidvoice` command are on the Mac. Confirm the tools in the extension's permission screen, then ask Claude for a recent meeting.

## Claude Code

The plugin is `plugins/fluidvoice`. The repo root is a marketplace (`.claude-plugin/marketplace.json`).

Once this is on the default branch of `altic-dev/FluidVoice`:

```bash
claude plugin marketplace add altic-dev/FluidVoice
claude plugin install fluidvoice@fluidvoice
```

Inside a Claude Code session the same steps are `/plugin marketplace add altic-dev/FluidVoice` and `/plugin install fluidvoice@fluidvoice`.

From a checkout of this branch, before it is merged:

```bash
claude plugin marketplace add .
claude plugin install fluidvoice@fluidvoice
```

Or load the directory without the marketplace:

```bash
claude --plugin-dir plugins/fluidvoice
```

Claude Code needs `node` on `PATH` (18 or newer). The server shows up as `plugin:fluidvoice:meetings`. Run `/mcp` to confirm it. A skill in `skills/fluidvoice-meetings` tells Claude when to use the tools.

`claude plugin validate plugins/fluidvoice` and `claude plugin validate .` are the checks Claude Code documents. They are not run in this repository's Linux tests because the CLI is not installed here.

## ChatGPT

ChatGPT on the web does not speak stdio and does not accept a `localhost` URL. The current custom-MCP flow is **ChatGPT → Plugins → Add custom MCP server**. The connection is a **Server URL** (SSE or streamable HTTP) or a **Secure MCP Tunnel**. A public plugin submission needs a stable public HTTPS endpoint. This package does not provide one, and the HTTP mode refuses every address except `127.0.0.1`, `localhost`, and `::1`.

What does work is [Secure MCP Tunnel](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels). `tunnel-client` runs on the Mac, makes an outbound connection to OpenAI, and forwards MCP requests to a private server. ChatGPT still receives the tool results, so a transcript leaves the Mac when someone asks ChatGPT to read it. The FluidVoice server itself never calls the network.

Stdio, which is the same process Claude uses:

```bash
export CONTROL_PLANE_API_KEY="sk-..."
tunnel-client init \
  --sample sample_mcp_stdio_local \
  --profile fluidvoice \
  --tunnel-id tunnel_... \
  --mcp-command "node /absolute/path/to/FluidVoice/plugins/fluidvoice/server/index.mjs"
tunnel-client doctor --profile fluidvoice --explain
tunnel-client run --profile fluidvoice
```

Or the loopback streamable HTTP endpoint:

```bash
node server/index.mjs --http --port 8765
```

That listens on `http://127.0.0.1:8765/mcp` only. Point the tunnel at it with `--mcp-server-url http://127.0.0.1:8765/mcp` instead of `--mcp-command`. Set `FLUIDVOICE_MCP_TOKEN` if you want the listener to require `Authorization: Bearer <token>`.

In ChatGPT, add a custom MCP server, choose **Tunnel**, and select that tunnel. Choose **No authentication** unless you put auth on an HTTP server the tunnel is proxying. `search` and `fetch` are there for deep research and company knowledge. A normal custom MCP plugin does not require them; the other tools work too. Marking every tool `readOnlyHint: true` is what tells ChatGPT the calls are reads.

The [Apps SDK](https://developers.openai.com/plugins/build/app-quickstart) is an MCP server plus optional UI. Testing it uses the same custom MCP setup (public HTTPS or a tunnel). There is no local-only Apps SDK package for on-device data, so this repo does not ship one.

## Develop

```bash
cd plugins/fluidvoice
node --test
```

Tests use `test/fixture-cli.mjs` in place of the real command. They do not read a FluidVoice library. This checkout's Linux environment cannot build the Mac app or run the real `fluidvoice` binary.

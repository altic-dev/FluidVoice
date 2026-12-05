import { randomUUID } from "node:crypto";
import http from "node:http";

import { createServerState } from "./protocol.mjs";

const MAX_BODY_BYTES = 1_000_000;

export function assertLoopbackHost(host) {
  if (host === "127.0.0.1" || host === "localhost" || host === "::1") return host;
  throw new Error(
    `Refusing to listen on ${host}. This server stays on the local machine. ` +
      "ChatGPT cannot call a loopback port directly; use OpenAI Secure MCP Tunnel, which sends meeting text to ChatGPT when a tool is used. " +
      "A public listener is not provided.",
  );
}

export function parseHttpArgs(argv) {
  let host = "127.0.0.1";
  let port = 8765;
  for (let index = 0; index < argv.length; index += 1) {
    if (argv[index] === "--host") host = argv[index + 1] ?? "";
    if (argv[index] === "--port") port = Number(argv[index + 1]);
  }
  assertLoopbackHost(host);
  if (!Number.isInteger(port) || port < 0 || port > 65535) {
    throw new Error("--port must be an integer from 0 through 65535.");
  }
  return { host, port };
}

function isLocalOrigin(origin) {
  if (origin === "null") return true;
  try {
    const url = new URL(origin);
    return url.hostname === "127.0.0.1" || url.hostname === "localhost" || url.hostname === "[::1]" || url.hostname === "::1";
  } catch {
    return false;
  }
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        reject(Object.assign(new Error("Request too large."), { statusCode: 413 }));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}

function send(res, statusCode, body, headers = {}) {
  const payload = body == null ? "" : typeof body === "string" ? body : JSON.stringify(body);
  const contentType = body == null || typeof body === "string" ? "text/plain; charset=utf-8" : "application/json";
  res.writeHead(statusCode, {
    "content-type": contentType,
    "content-length": Buffer.byteLength(payload),
    ...headers,
  });
  res.end(payload);
}

function wantsEventStream(accept) {
  const header = accept ?? "";
  const json = header.includes("application/json");
  const events = header.includes("text/event-stream");
  if (!json && !events && header.trim() !== "") return "unsupported";
  return events && !json ? "sse" : "json";
}

/**
 * Streamable HTTP on a loopback address only. ChatGPT's cloud cannot reach this listener.
 * OpenAI's tunnel client can, and that path sends tool results to ChatGPT.
 */
export function startHttp({ host, port, handle }) {
  const sessions = new Map();
  // Requests that omit a session id share the latest initialize. A local tunnel client
  // can keep working if it does not echo Mcp-Session-Id.
  let looseState = createServerState();
  const token = process.env.FLUIDVOICE_MCP_TOKEN;

  const server = http.createServer(async (req, res) => {
    try {
      const origin = req.headers.origin;
      if (origin && !isLocalOrigin(origin)) {
        send(res, 403, "Origin not allowed.");
        return;
      }
      if (token) {
        if (req.headers.authorization !== `Bearer ${token}`) {
          send(res, 401, "Unauthorized.");
          return;
        }
      }

      const url = new URL(req.url ?? "/", "http://127.0.0.1");
      if (url.pathname !== "/mcp" && url.pathname !== "/mcp/") {
        send(res, 404, "Not found.");
        return;
      }

      const sessionHeader = req.headers["mcp-session-id"];
      const sessionId = Array.isArray(sessionHeader) ? sessionHeader[0] : sessionHeader;

      if (req.method === "GET") {
        send(res, 405, { jsonrpc: "2.0", id: null, error: { code: -32601, message: "GET is not supported. POST JSON-RPC to this URL." } }, {
          allow: "POST, DELETE",
        });
        return;
      }

      if (req.method === "DELETE") {
        if (!sessionId || !sessions.has(sessionId)) {
          send(res, 404, "Unknown session.");
          return;
        }
        sessions.delete(sessionId);
        res.writeHead(204);
        res.end();
        return;
      }

      if (req.method !== "POST") {
        send(res, 405, "Method not allowed.", { allow: "POST, DELETE" });
        return;
      }

      const accept = wantsEventStream(req.headers.accept);
      if (accept === "unsupported") {
        send(res, 406, "Accept must include application/json or text/event-stream.");
        return;
      }

      const raw = await readBody(req);
      let message;
      try {
        message = JSON.parse(raw.toString("utf8") || "null");
      } catch {
        send(res, 400, { jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } });
        return;
      }
      if (Array.isArray(message)) {
        send(res, 400, { jsonrpc: "2.0", id: null, error: { code: -32600, message: "JSON-RPC batches are not supported." } });
        return;
      }

      let state = looseState;
      let createdSession = null;
      if (message?.method === "initialize") {
        createdSession = randomUUID();
        looseState = createServerState();
        state = looseState;
        sessions.set(createdSession, state);
      } else if (sessionId) {
        state = sessions.get(sessionId);
        if (!state) {
          send(res, 404, { jsonrpc: "2.0", id: message?.id ?? null, error: { code: -32001, message: "Unknown session." } });
          return;
        }
      }

      const response = await handle(message, state);
      const headers = createdSession ? { "mcp-session-id": createdSession } : {};
      if (!response) {
        res.writeHead(202, headers);
        res.end();
        return;
      }
      if (accept === "sse") {
        const payload = `event: message\ndata: ${JSON.stringify(response)}\n\n`;
        res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", ...headers });
        res.end(payload);
        return;
      }
      send(res, 200, response, headers);
    } catch (error) {
      const statusCode = error.statusCode || 500;
      if (!res.headersSent) send(res, statusCode, error.message || "Request failed.");
    }
  });

  return new Promise((resolve, reject) => {
    server.on("error", reject);
    server.listen(port, host, () => {
      const address = server.address();
      const shownPort = address && typeof address === "object" ? address.port : port;
      console.error(`FluidVoice MCP listening on http://${host}:${shownPort}/mcp`);
      resolve(server);
    });
  });
}

import { INSTRUCTIONS, TOOLS } from "./tools.mjs";

export const SERVER_NAME = "fluidvoice";
export const SERVER_VERSION = "0.1.0";
export const PROTOCOL_VERSIONS = ["2024-11-05", "2025-03-26", "2025-06-18"];

export function createServerState() {
  return { initialized: false, protocolVersion: PROTOCOL_VERSIONS.at(-1) };
}

export function negotiateProtocol(clientVersion) {
  if (PROTOCOL_VERSIONS.includes(clientVersion)) return clientVersion;
  return PROTOCOL_VERSIONS.at(-1);
}

function result(id, value) {
  return { jsonrpc: "2.0", id, result: value };
}

function failure(id, code, message) {
  return { jsonrpc: "2.0", id: id ?? null, error: { code, message } };
}

/**
 * One JSON-RPC message from an MCP client. Notifications return null.
 * `callTool` is `(name, args) => tool result`.
 */
export async function handleMessage(message, { callTool, state }) {
  if (!message || typeof message !== "object" || Array.isArray(message)) {
    return failure(null, -32600, "Invalid Request");
  }
  const { id, method } = message;
  const isResponse = message.result !== undefined || message.error !== undefined;
  if (isResponse && method == null) return null;
  if (typeof method !== "string" || method === "") return failure(id ?? null, -32600, "Invalid Request");

  const isRequest = Object.prototype.hasOwnProperty.call(message, "id") && id !== null && id !== undefined;
  if (!isRequest) {
    if (method === "notifications/initialized" || method.startsWith("notifications/")) return null;
    return null;
  }

  if (method === "initialize") {
    if (state.initialized) return failure(id, -32600, "Server already initialized");
    const version = negotiateProtocol(message.params?.protocolVersion);
    state.initialized = true;
    state.protocolVersion = version;
    return result(id, {
      protocolVersion: version,
      capabilities: { tools: { listChanged: false } },
      serverInfo: { name: SERVER_NAME, version: SERVER_VERSION },
      instructions: INSTRUCTIONS,
    });
  }

  if (!state.initialized) return failure(id, -32600, "Server not initialized");

  switch (method) {
    case "ping":
      return result(id, {});
    case "tools/list":
      return result(id, { tools: TOOLS });
    case "tools/call": {
      const params = message.params ?? {};
      if (typeof params.name !== "string" || params.name === "") {
        return failure(id, -32602, "tools/call requires a tool name.");
      }
      const toolResult = await callTool(params.name, params.arguments ?? {});
      return result(id, toolResult);
    }
    default:
      return failure(id, -32601, `Method not found: ${method}`);
  }
}

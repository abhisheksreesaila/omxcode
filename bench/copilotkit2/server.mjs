// One Node server for CopilotKit 2.0: its runtime at /api/copilotkit (multi-route: POST /api/copilotkit/agent/<id>/run
// takes an AG-UI RunAgentInput and streams AG-UI events back as SSE), and the built race app (dist/) on every other path.
//
//   AGUI_URL   (required) the AG-UI agent the runtime fronts as agent "bench" (an @ag-ui/client HttpAgent)
//   PORT       default 5190
//   GENUI      "off" sets the runtime's generativeUI to false (the race: its middleware would claim a tool named
//              render_ui); unset keeps CopilotKit's default (C5: runs whose envelope says transport "tool" get its
//              generative-UI middlewares, exactly as its own React client's runs do)
//   QWEN_URL   optional: also serve agent "qwen", CopilotKit's BuiltInAgent (a TanStack AI OpenAI-compatible adapter)
//              on an OpenAI-compatible server, e.g. http://127.0.0.1:8181/v1; QWEN_MODEL names the model
//   RUN_LOG    "1" prints one JSON line per agent request: {"route","agent","status","events","ms"}
import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

// A benchmark runner should not phone home: CopilotKit's runtime telemetry is off unless asked for.
process.env.COPILOTKIT_TELEMETRY_DISABLED ??= "true";
process.env.DO_NOT_TRACK ??= "1";
const { CopilotKitRuntime, createCopilotKitRuntimeHandler } = await import("@copilotkit/runtime");
const VERSION = JSON.parse(await readFile(new URL("./node_modules/@copilotkit/runtime/package.json", import.meta.url), "utf8")).version;
const { createCopilotKitNodeHandler } = await import("@copilotkit/runtime/node");
const { HttpAgent } = await import("@ag-ui/client");

const PORT = Number(process.env.PORT || 5190);
const AGUI_URL = process.env.AGUI_URL;
if (!AGUI_URL) {
  console.error("AGUI_URL is required (the AG-UI agent's HTTP endpoint)");
  process.exit(1);
}

const agents = { bench: new HttpAgent({ url: AGUI_URL }) };
if (process.env.QWEN_URL) {
  const { BuiltInAgent } = await import("@copilotkit/runtime/agent");
  const { openaiCompatibleText } = await import("@tanstack/ai-openai/compatible");
  // (2.0's BuiltInAgent runs TanStack AI adapters; a local llama-server speaks OpenAI's chat completions)
  const model = openaiCompatibleText(process.env.QWEN_MODEL || "qwen", { name: "local", baseURL: process.env.QWEN_URL, apiKey: "none", api: "chat-completions" });
  agents.qwen = new BuiltInAgent({ model });
}

const options = { agents };
if (process.env.GENUI === "off") options.generativeUI = false;
const runtime = new CopilotKitRuntime(options);
const copilot = createCopilotKitNodeHandler(createCopilotKitRuntimeHandler({ runtime, basePath: "/api/copilotkit" }));

const DIST = join(fileURLToPath(new URL(".", import.meta.url)), "dist");
const TYPES = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".svg": "image/svg+xml", ".json": "application/json" };

async function serveStatic(req, res) {
  const path = normalize(decodeURIComponent(new URL(req.url, "http://x").pathname)).replace(/^(\.\.[/\\])+/, "");
  let file = join(DIST, path);
  if (!file.startsWith(DIST)) return res.writeHead(403).end();
  let body;
  try {
    body = await readFile(file);
  } catch {
    file = join(DIST, "index.html");
    body = await readFile(file);
  }
  res.writeHead(200, { "content-type": TYPES[extname(file)] || "application/octet-stream" }).end(body);
}

// RUN_LOG: count the SSE events each agent request streamed back (one "data:" frame each).
function logged(req, res) {
  const m = new URL(req.url, "http://x").pathname.match(/\/agent\/([^/]+)\/(run|connect|stop)/);
  if (process.env.RUN_LOG !== "1" || !m) return;
  const t0 = performance.now();
  const chunks = [];
  const write = res.write.bind(res);
  res.write = (chunk, ...rest) => {
    chunks.push(typeof chunk === "string" ? Buffer.from(chunk) : Buffer.from(chunk));
    return write(chunk, ...rest);
  };
  res.on("finish", () => console.log(JSON.stringify({ route: m[2], agent: decodeURIComponent(m[1]), status: res.statusCode, events: (Buffer.concat(chunks).toString("utf8").match(/(^|\n)data:/g) || []).length, ms: Math.round(performance.now() - t0) })));
}

createServer((req, res) => {
  if (req.url.startsWith("/api/copilotkit")) {
    logged(req, res);
    return copilot(req, res);
  }
  serveStatic(req, res).catch((e) => res.writeHead(500).end(String(e)));
}).listen(PORT, "127.0.0.1", () => console.log(`CopilotKit runtime ${VERSION} http://127.0.0.1:${PORT}/api/copilotkit  (agent "bench" -> ${AGUI_URL}${agents.qwen ? `, agent "qwen" -> ${process.env.QWEN_URL}` : ""})`));

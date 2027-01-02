import path from "node:path";
import { pathToFileURL } from "node:url";
import {
  LOCKED_MODEL,
  SESSION_EXPORT_TIMEOUT_MS,
  DEFAULT_LEDGER_PATH,
  DEFAULT_ALLOWED_ROOTS_FILE,
  DEFAULT_OPENCODE_CONFIG_DIR,
  readOpencodeProConfig,
  loadAllowedRootsPolicy,
  executeValidatedDelegate,
} from "./validator.mjs";

const REPO_ROOT = "F:\\Codex\\Projects\\OpenCode-Delegate-MCP\\repo";
const OPENCODE_BIN = "F:\\Codex\\Projects\\OpenCode-DeepSeek\\bin\\opencode.exe";
const DEFAULT_TIMEOUT_MS = 300_000;

const importFromRepo = (rel) => import(pathToFileURL(path.join(REPO_ROOT, rel)).href);

const { McpServer } = await importFromRepo("node_modules/@modelcontextprotocol/sdk/dist/esm/server/mcp.js");
const { StdioServerTransport } = await importFromRepo("node_modules/@modelcontextprotocol/sdk/dist/esm/server/stdio.js");
const { z } = await importFromRepo("node_modules/zod/index.js");
const { OpenCodeBackend } = await importFromRepo("dist/backend.js");

export function createGuardedServer(deps = {}) {
  const backend = deps.backend ?? new OpenCodeBackend();
  const opencodeBin = deps.opencodeBin ?? OPENCODE_BIN;
  const timeoutMs = deps.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  const ledgerPath = deps.ledgerPath ?? DEFAULT_LEDGER_PATH;
  const verifySessionModel = deps.verifySessionModel;
  const validationOpts = deps.validationOpts ?? {};

  const server = new McpServer({
    name: "opencode-delegate-v4pro-guarded",
    version: "1.0.0",
  });

  // 1. get_delegate_config (read-only)
  server.registerTool(
    "get_delegate_config",
    {
      title: "Read locked DeepSeek V4 Pro delegation configuration",
      description:
        "Returns the active read-only server configuration for the Antigravity DeepSeek V4 Pro guarded MCP server.",
      inputSchema: {
        response_format: z.enum(["markdown", "json"]).default("json"),
      },
    },
    async () => {
      const policy = loadAllowedRootsPolicy(validationOpts);
      const proCfg = readOpencodeProConfig(deps.opencodeConfigDir ?? DEFAULT_OPENCODE_CONFIG_DIR);
      const payload = {
        mode: "hard_guarded_v4_pro",
        locked_model: LOCKED_MODEL,
        opencode_bin: opencodeBin,
        opencode_config_dir: proCfg.opencode_config_dir,
        configured_max_tokens: proCfg.configured_max_tokens,
        configured_build_steps: proCfg.configured_build_steps,
        configured_http_timeout_ms: proCfg.configured_http_timeout_ms,
        thinking_type: proCfg.thinking_type,
        default_agent: "build",
        auto_approve: false,
        timeout_ms: timeoutMs,
        session_export_timeout_ms: SESSION_EXPORT_TIMEOUT_MS,
        explicit_directory_required: true,
        allowed_roots_enforced: true,
        allowed_roots_file: DEFAULT_ALLOWED_ROOTS_FILE,
        allowed_roots_count: Array.isArray(policy.allowedRoots) ? policy.allowedRoots.length : 0,
        session_reuse_allowed: false,
        profiles_allowed: false,
        raw_logs_enabled: process.env.ANTIGRAVITY_DEEPSEEK_SAVE_RAW_LOGS === "1",
        ledger_path: ledgerPath,
      };
      return {
        content: [{ type: "text", text: JSON.stringify(payload, null, 2) }],
        structuredContent: payload,
      };
    }
  );

  // 2. list_models (read-only)
  server.registerTool(
    "list_models",
    {
      title: "List available OpenCode models",
      description:
        "Checks OpenCode CLI for available provider/model IDs. Note: this guarded server only permits deepseek/deepseek-v4-pro for execution.",
      inputSchema: {
        provider: z.string().min(1).optional(),
        contains: z.string().min(1).optional(),
        limit: z.number().int().min(1).max(1000).default(200),
        response_format: z.enum(["markdown", "json"]).default("json"),
      },
    },
    async (args) => {
      // opencode.exe models rejects positional provider args; filter locally in JS instead
      const allModels = await backend.listModels(opencodeBin);
      let models = allModels;
      if (args.provider) {
        const prefix = args.provider.toLowerCase() + "/";
        models = models.filter((m) => m.toLowerCase().startsWith(prefix));
      }
      if (args.contains) {
        const needle = args.contains.toLowerCase();
        models = models.filter((m) => m.toLowerCase().includes(needle));
      }
      const total = models.length;
      const sliced = models.slice(0, args.limit ?? 200);
      const payload = {
        total,
        count: sliced.length,
        locked_model: LOCKED_MODEL,
        locked_model_available: allModels.includes(LOCKED_MODEL),
        models: sliced,
      };
      return {
        content: [{ type: "text", text: JSON.stringify(payload, null, 2) }],
        structuredContent: payload,
      };
    }
  );

  // 3. delegate_task (strictly validated)
  server.registerTool(
    "delegate_task",
    {
      title: "Delegate a bounded coding task to DeepSeek V4 Pro",
      description:
        "Runs a self-contained coding/documentation/test-writing task via OpenCode strictly locked to deepseek/deepseek-v4-pro. " +
        "Requires an explicit full Windows absolute `directory`. Rejects any non-Pro `model`, `profile`, `auto_approve=true`, " +
        "`session`, `continue_session`, forbidden tool/install directories, and out-of-bounds `files` attachments. " +
        "Returns structured JSON distinguishing `requested_model` vs verified `actual_model`.",
      inputSchema: {
        directory: z.string().describe("Required full Windows absolute path of the target project directory."),
        task: z.string().describe("Complete self-contained instructions, file constraints, and acceptance criteria."),
        task_id: z.string().describe("Required unified safe task ID (^[A-Za-z0-9._-]{1,64}$) shared across the user request."),
        attempt_id: z.union([z.string(), z.number().int().positive()]).describe("Required attempt number (1..99) for this subtask."),
        subtask_id: z.string().optional().describe("Optional safe subtask ID (^[A-Za-z0-9._-]{1,32}$) to distinguish parallel independent subtasks."),
        model: z.string().optional().describe("Must be 'deepseek/deepseek-v4-pro' (any other value is rejected)."),
        auto_approve: z.boolean().optional().describe("Must be false; true is rejected."),
        response_format: z.enum(["json", "markdown"]).default("json"),
        files: z.array(z.string()).optional().describe("Optional attachment paths strictly inside `directory`."),
        agent: z.string().optional(),
        variant: z.string().optional(),
        // Explicitly accepted in schema only so our validator returns a clear policy rejection error
        profile: z.string().optional(),
        session: z.string().optional(),
        continue_session: z.boolean().optional(),
      },
    },
    async (args) => {
      const result = await executeValidatedDelegate(args, {
        backend,
        opencodeBin,
        timeoutMs,
        verifySessionModel,
        ledgerPath,
        validationOpts,
      });
      return {
        content: [{ type: "text", text: JSON.stringify(result, null, 2) }],
        structuredContent: result,
        isError: !result.ok,
      };
    }
  );

  return server;
}

export async function startStdioServer() {
  const server = createGuardedServer();
  const transport = new StdioServerTransport();
  await server.connect(transport);
  console.error("[opencode-delegate-v4pro-guarded] running via stdio (model locked to deepseek/deepseek-v4-pro)");
}

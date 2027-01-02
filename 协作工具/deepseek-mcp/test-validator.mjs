import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  LOCKED_MODEL,
  isDriveRootPath,
  normWin,
  isFullWindowsAbsPath,
  validateDirectory,
  extractModelFromSessionExport,
  executeValidatedDelegate,
} from "./validator.mjs";
import { createGuardedServer } from "./server.mjs";

const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "ds-guard-test-"));
const projDir = path.join(tmpRoot, "proj_alpha");
const outsideDir = path.join(tmpRoot, "proj_outside");
fs.mkdirSync(projDir, { recursive: true });
fs.mkdirSync(outsideDir, { recursive: true });
const insideFile = path.join(projDir, "ok.txt");
const outsideFile = path.join(outsideDir, "secret.txt");
fs.writeFileSync(insideFile, "hello", "utf8");
fs.writeFileSync(outsideFile, "top-secret", "utf8");
const ledgerPath = path.join(tmpRoot, "ledger.jsonl");

const testValidationOpts = { allowedRoots: [tmpRoot] };

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`PASS: ${name}`);
}

class MockBackend {
  constructor(handler) {
    this.spawnCount = 0;
    this.lastReq = null;
    this.handler = handler;
  }
  async run(req) {
    this.spawnCount++;
    this.lastReq = req;
    if (this.handler) return this.handler(req);
    return {
      ok: true,
      text: "mock-ok",
      sessionId: "ses_mock_001",
      model: req.model,
      usage: { inputTokens: 120, outputTokens: 30, reasoningTokens: 0, cacheReadTokens: 40, cacheWriteTokens: 0, cost: 0.0012 },
      actions: [{ tool: "write", status: "completed" }],
      durationMs: 250,
    };
  }
  async listModels() {
    return ["deepseek/deepseek-flash", "deepseek/deepseek-v4-pro"];
  }
}

try {
  await test("drive root detection & normWin never produces bare 'f:'", async () => {
    assert.equal(isDriveRootPath("F:\\"), true);
    assert.equal(isDriveRootPath("C:\\"), true);
    assert.equal(isDriveRootPath("G:\\\\"), true);
    assert.equal(isDriveRootPath("F:\\Codex"), false);
    assert.equal(normWin("F:\\"), "f:\\");
    assert.equal(normWin("C:\\"), "c:\\");
    assert.equal(normWin("F:\\Codex\\Projects\\"), "f:\\codex\\projects");
  });

  await test("isFullWindowsAbsPath rejects relative, root-relative, drive-relative, UNC, POSIX", async () => {
    assert.equal(isFullWindowsAbsPath("F:\\proj"), true);
    assert.equal(isFullWindowsAbsPath("relative\\dir"), false);
    assert.equal(isFullWindowsAbsPath(".\\dir"), false);
    assert.equal(isFullWindowsAbsPath("\\root-relative"), false);
    assert.equal(isFullWindowsAbsPath("F:drive-relative"), false);
    assert.equal(isFullWindowsAbsPath("\\\\server\\share"), false);
    assert.equal(isFullWindowsAbsPath("/unix/path"), false);
  });

  await test("production allowed-roots.json blocks unauthorized temp dir with 0 spawns", async () => {
    const mock = new MockBackend();
    const res = await executeValidatedDelegate(
      { directory: projDir, task: "do x", model: LOCKED_MODEL, task_id: "t-unauth", attempt_id: 1 },
      { backend: mock, opencodeBin: "mock-opencode", ledgerPath }
    );
    assert.equal(res.ok, false);
    assert.equal(res.validation_failed, true);
    assert.equal(mock.spawnCount, 0);
  });

  if (fs.existsSync("G:\\Codex\\Projects\\DG-202602_Quadruped")) {
    await test("production allowed-roots.json allows cross-drive project G:\\Codex\\Projects\\DG-202602_Quadruped", async () => {
      const check = validateDirectory("G:\\Codex\\Projects\\DG-202602_Quadruped");
      assert.equal(check.ok, true, check.error);
    });
  }

  const home = process.env.USERPROFILE || os.homedir();
  const baseValid = { directory: projDir, task: "do x", model: LOCKED_MODEL, task_id: "t-neg", attempt_id: 1 };
  const negativeCases = [
    ["P0-3 missing task_id in global mode", { directory: projDir, task: "do x", model: LOCKED_MODEL, attempt_id: 1 }],
    ["P0-3 missing attempt_id in global mode", { directory: projDir, task: "do x", model: LOCKED_MODEL, task_id: "t-no-att" }],
    ["P0-3 unsafe subtask_id with spaces", { ...baseValid, subtask_id: "bad subtask" }],
    ["drive root C:\\", { ...baseValid, directory: "C:\\" }],
    ["drive root F:\\", { ...baseValid, directory: "F:\\" }],
    ["drive root G:\\", { ...baseValid, directory: "G:\\" }],
    ["user home %USERPROFILE%", { ...baseValid, directory: home }],
    ["system dir C:\\Windows", { ...baseValid, directory: "C:\\Windows" }],
    ["config dir .codex", { ...baseValid, directory: path.win32.join(home, ".codex") }],
    ["config dir .gemini", { ...baseValid, directory: path.win32.join(home, ".gemini") }],
    ["collection parent F:\\Codex\\Projects", { ...baseValid, directory: "F:\\Codex\\Projects" }],
    ["collection parent F:\\Codex", { ...baseValid, directory: "F:\\Codex" }],
    ["acceptance collection parent", { ...baseValid, directory: "F:\\Codex\\Projects\\多agent协作\\协作工具\\验收" }],
    ["wrong model (flash)", { ...baseValid, model: "deepseek/deepseek-flash" }],
    ["wrong model (other)", { ...baseValid, model: "openai/gpt-5" }],
    ["profile override attempt", { ...baseValid, profile: "cheap" }],
    ["missing directory", { task: "do x", model: LOCKED_MODEL, task_id: "t-nodir", attempt_id: 1 }],
    ["relative directory", { ...baseValid, directory: ".\\proj_alpha" }],
    ["root-relative directory", { ...baseValid, directory: "\\Windows" }],
    ["drive-relative directory", { ...baseValid, directory: "F:proj_alpha" }],
    ["nonexistent directory", { ...baseValid, directory: path.join(tmpRoot, "does_not_exist") }],
    ["file used as directory", { ...baseValid, directory: insideFile }],
    ["forbidden tool root", { ...baseValid, directory: "F:\\Codex\\Projects\\多agent协作\\协作工具" }],
    ["forbidden smoke dir", { ...baseValid, directory: "F:\\Codex\\Projects\\OpenCode-Delegate-MCP\\tests\\smoke" }],
    ["out-of-bounds relative attachment (..)", { ...baseValid, files: ["..\\proj_outside\\secret.txt"] }],
    ["out-of-bounds absolute attachment", { ...baseValid, files: [outsideFile] }],
    ["nonexistent attachment", { ...baseValid, files: ["missing.txt"] }],
    ["session reuse rejected", { ...baseValid, session: "ses_old" }],
    ["continue_session rejected", { ...baseValid, continue_session: true }],
    ["auto_approve=true rejected", { ...baseValid, auto_approve: true }],
    ["sensitive prose in task_id rejected", { ...baseValid, task_id: "secret client name with spaces" }],
    ["empty task rejected", { ...baseValid, task: "   " }],
  ];

  for (const [label, args] of negativeCases) {
    await test(`negative: ${label} -> rejected with 0 backend spawns`, async () => {
      const mock = new MockBackend();
      const res = await executeValidatedDelegate(args, {
        backend: mock,
        opencodeBin: "mock-opencode",
        ledgerPath,
        validationOpts: testValidationOpts,
      });
      assert.equal(res.ok, false, `Expected failure for ${label}`);
      assert.equal(res.validation_failed, true);
      assert.equal(mock.spawnCount, 0, `Backend must NOT spawn for ${label}`);
    });
  }

  await test("actual_model=unknown -> unverified, ok=false, blocks auto-accept and auto-retry", async () => {
    const mock = new MockBackend();
    const res = await executeValidatedDelegate(
      { directory: projDir, task: "write output", model: LOCKED_MODEL, files: ["ok.txt"], task_id: "task-unver-1", attempt_id: 1 },
      {
        backend: mock,
        opencodeBin: "mock-opencode",
        ledgerPath,
        validationOpts: testValidationOpts,
        verifySessionModel: async () => ({
          actualModel: "unknown",
          modelsObserved: [],
          evidence: "unverified_export_failed",
          sessionDirectory: projDir,
          rawUsage: null,
        }),
      }
    );
    assert.equal(mock.spawnCount, 1);
    assert.equal(res.ok, false);
    assert.equal(res.verification_status, "unverified");
    assert.equal(res.auto_accept_allowed, false);
    assert.equal(res.auto_retry_allowed, false);
    assert.equal(res.error_code, "model_unverified");
  });

  await test("P0-2 partial export (tokens present, cost & cache missing) -> cost_amount=null, weighted=null", async () => {
    const mock = new MockBackend(async (req) => ({
      ok: true,
      text: "ok",
      sessionId: "ses_partial",
      model: req.model,
      // Simulate OpenCodeBackend coercing missing cost/cache to 0
      usage: { inputTokens: 500, outputTokens: 50, reasoningTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0, cost: 0 },
      actions: [],
      durationMs: 200,
    }));
    const exported = extractModelFromSessionExport({
      info: {
        model: { providerID: "deepseek", id: "deepseek-v4-pro" },
        location: { directory: projDir },
        tokens: { input: 500, output: 50 }, // cache & cost omitted!
      },
      messages: [{ type: "assistant", model: { providerID: "deepseek", id: "deepseek-v4-pro" } }],
    });
    const res = await executeValidatedDelegate(
      { directory: projDir, task: "write output", task_id: "task-partial-1", attempt_id: 1, subtask_id: "subA" },
      { backend: mock, opencodeBin: "mock-opencode", ledgerPath, validationOpts: testValidationOpts, verifySessionModel: async () => exported }
    );
    assert.equal(res.ok, true);
    assert.equal(res.subtask_id, "subA");
    assert.equal(res.usage.uncached_input_tokens, 500);
    assert.equal(res.usage.output_tokens, 50);
    assert.equal(res.usage.cached_input_tokens, null);
    assert.equal(res.usage.weighted_tokens, null);
    assert.equal(res.usage.cost_amount, null);
    assert.equal(res.usage.cost_currency, "unknown");
  });

  await test("P0-2 backend zero cost without export evidence -> cost_amount=null (not disguised as 0)", async () => {
    const mock = new MockBackend(async (req) => ({
      ok: true,
      text: "ok",
      sessionId: "ses_noexp",
      model: req.model,
      usage: { inputTokens: 500, outputTokens: 50, reasoningTokens: 0, cacheReadTokens: 100, cacheWriteTokens: 0, cost: 0 },
      actions: [],
      durationMs: 200,
    }));
    const res = await executeValidatedDelegate(
      { directory: projDir, task: "write output", task_id: "task-zero-ambig", attempt_id: 1 },
      {
        backend: mock,
        opencodeBin: "mock-opencode",
        ledgerPath,
        validationOpts: testValidationOpts,
        verifySessionModel: async () => ({
          actualModel: LOCKED_MODEL,
          modelsObserved: [LOCKED_MODEL],
          evidence: "opencode_session_export",
          sessionDirectory: projDir,
          rawUsage: null,
        }),
      }
    );
    assert.equal(res.usage.cost_amount, null);
    assert.equal(res.usage.cost_source, "unknown_backend_zero_ambiguous");
  });

  await test("P0-2 explicit known zero in raw export preserved as 0 (not null)", async () => {
    const mock = new MockBackend();
    const exported = extractModelFromSessionExport({
      info: {
        model: { providerID: "deepseek", id: "deepseek-v4-pro" },
        location: { directory: projDir },
        cost: 0,
        tokens: { input: 500, output: 50, reasoning: 0, cache: { read: 0, write: 0 } },
      },
      messages: [{ type: "assistant", model: { providerID: "deepseek", id: "deepseek-v4-pro" } }],
    });
    const res = await executeValidatedDelegate(
      { directory: projDir, task: "write output", task_id: "task-known-zero", attempt_id: 1 },
      { backend: mock, opencodeBin: "mock-opencode", ledgerPath, validationOpts: testValidationOpts, verifySessionModel: async () => exported }
    );
    assert.equal(res.ok, true);
    assert.equal(res.usage.cached_input_tokens, 0);
    assert.equal(res.usage.cost_amount, 0);
    assert.equal(res.usage.weighted_tokens, 700);
    assert.equal(res.usage.cost_currency, "unconfirmed_provider_unit");
    assert.equal(res.usage.cost_unit, "opencode_reported_cost");
    assert.equal(res.usage.cost_source, "opencode_session_export");
  });

  await test("session_directory mismatch -> failed, error_code=directory_mismatch", async () => {
    const mock = new MockBackend();
    const exported = extractModelFromSessionExport({
      info: { model: { providerID: "deepseek", id: "deepseek-v4-pro" }, location: { directory: outsideDir } },
      messages: [{ type: "assistant", model: { providerID: "deepseek", id: "deepseek-v4-pro" } }],
    });
    const res = await executeValidatedDelegate(
      { directory: projDir, task: "write output", task_id: "task-dirmis-1", attempt_id: 1 },
      { backend: mock, opencodeBin: "mock-opencode", ledgerPath, validationOpts: testValidationOpts, verifySessionModel: async () => exported }
    );
    assert.equal(res.ok, false);
    assert.equal(res.verification_status, "failed");
    assert.equal(res.error_code, "directory_mismatch");
  });

  await test("actual model mismatch -> failed, error_code=model_mismatch", async () => {
    const mock = new MockBackend();
    const exported = extractModelFromSessionExport({
      info: { model: { providerID: "deepseek", id: "deepseek-flash" }, location: { directory: projDir } },
      messages: [{ type: "assistant", model: { providerID: "deepseek", id: "deepseek-flash" } }],
    });
    const res = await executeValidatedDelegate(
      { directory: projDir, task: "write output", task_id: "task-mis-1", attempt_id: 1 },
      { backend: mock, opencodeBin: "mock-opencode", ledgerPath, validationOpts: testValidationOpts, verifySessionModel: async () => exported }
    );
    assert.equal(res.ok, false);
    assert.equal(res.verification_status, "failed");
    assert.equal(res.error_code, "model_mismatch");
  });

  await test("extractModelFromSessionExport tracks assistant_turns, length_truncations, and hit_step_limit", async () => {
    const mock = new MockBackend();
    const msgs = Array.from({ length: 20 }, (_, i) => ({
      type: "assistant",
      finish: i === 5 || i === 12 ? "length" : i === 19 ? "stop" : "tool-calls",
      model: { providerID: "deepseek", id: "deepseek-v4-pro" },
    }));
    const exported = extractModelFromSessionExport(
      {
        info: {
          model: { providerID: "deepseek", id: "deepseek-v4-pro" },
          location: { directory: projDir },
          cost: 0.05,
          tokens: { input: 500, output: 1000, reasoning: 0, cache: { read: 200, write: 0 } },
        },
        messages: msgs,
      },
      20
    );
    assert.equal(exported.assistantTurns, 20);
    assert.equal(exported.lengthTruncations, 2);
    assert.equal(exported.hitStepLimit, true);

    const res = await executeValidatedDelegate(
      { directory: projDir, task: "write output", task_id: "task-trunc-1", attempt_id: 1 },
      { backend: mock, opencodeBin: "mock-opencode", ledgerPath, validationOpts: testValidationOpts, verifySessionModel: async () => exported }
    );
    assert.equal(res.assistant_turns, 20);
    assert.equal(res.length_truncations, 2);
    assert.equal(res.hit_step_limit, true);
  });

  await test("ledger is strictly sanitized: no project_name, no raw error text, no prompt text", async () => {
    const raw = fs.readFileSync(ledgerPath, "utf8");
    assert.equal(raw.includes("proj_alpha"), false);
    assert.equal(raw.includes("write output"), false);
    const lines = raw.trim().split("\n");
    assert.equal(lines.length, 7);
    for (const line of lines) {
      const rec = JSON.parse(line);
      assert.equal("project_name" in rec, false);
      assert.equal("error_summary" in rec, false);
      assert.ok(rec.event_id && rec.task_id && rec.subtask_id && rec.error_code);
    }
  });

  await test("MCP server registers only 3 guarded tools and exposes isolated Pro config parameters", async () => {
    const mock = new MockBackend();
    const server = createGuardedServer({ backend: mock, ledgerPath, validationOpts: testValidationOpts });
    const toolNames = Object.keys(server._registeredTools ?? {});
    assert.deepEqual(toolNames.sort(), ["delegate_task", "get_delegate_config", "list_models"]);
    const cfgOut = await server._registeredTools.get_delegate_config.handler({ response_format: "json" });
    assert.equal(cfgOut.structuredContent.timeout_ms, 300_000);
    assert.equal(cfgOut.structuredContent.configured_max_tokens, 16384);
    assert.equal(cfgOut.structuredContent.configured_build_steps, 20);
    assert.equal(cfgOut.structuredContent.configured_http_timeout_ms, 180_000);
    assert.equal(cfgOut.structuredContent.thinking_type, "disabled");
  });

  await test("list_models filters provider locally without passing positional provider to opencode CLI", async () => {
    let passedProviderArg = "UNSET";
    const mock = {
      async listModels(_bin, providerArg) {
        passedProviderArg = providerArg;
        return ["deepseek/deepseek-flash", "deepseek/deepseek-v4-pro", "openai/gpt-5"];
      },
    };
    const server = createGuardedServer({ backend: mock, ledgerPath, validationOpts: testValidationOpts });
    const listTool = server._registeredTools.list_models;
    const out = await listTool.handler({ provider: "deepseek", limit: 1, response_format: "json" });
    assert.equal(passedProviderArg, undefined, "Must NOT pass positional provider arg to backend.listModels");
    assert.equal(out.structuredContent.total, 2);
    assert.equal(out.structuredContent.count, 1);
    assert.equal(out.structuredContent.locked_model_available, true);
  });

  console.log(`\nALL ${passed} NODE VALIDATOR TESTS PASSED (0 real opencode spawns).`);
} finally {
  fs.rmSync(tmpRoot, { recursive: true, force: true });
}

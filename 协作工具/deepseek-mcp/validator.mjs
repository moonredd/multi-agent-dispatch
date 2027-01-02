import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import os from "node:os";
import { spawnSync } from "node:child_process";

export const LOCKED_MODEL = "deepseek/deepseek-v4-pro";
export const SESSION_EXPORT_TIMEOUT_MS = 8_000;

export const DEFAULT_TOOL_ROOT = "F:\\Codex\\Projects\\多agent协作\\协作工具";
export const DEFAULT_LEDGER_PATH = path.join(DEFAULT_TOOL_ROOT, "metrics", "ledger.jsonl");
export const DEFAULT_ALLOWED_ROOTS_FILE = path.join(DEFAULT_TOOL_ROOT, "allowed-roots.json");
export const DEFAULT_OPENCODE_CONFIG_DIR = path.join(DEFAULT_TOOL_ROOT, "deepseek-mcp", "opencode-config");

export function readOpencodeProConfig(configDir = DEFAULT_OPENCODE_CONFIG_DIR) {
  const cfgFile = path.join(configDir, "opencode", "opencode.json");
  const out = {
    opencode_config_dir: configDir,
    opencode_config_file: cfgFile,
    exists: false,
    configured_max_tokens: null,
    configured_build_steps: null,
    configured_http_timeout_ms: null,
    thinking_type: null,
  };
  try {
    if (!fs.existsSync(cfgFile)) return out;
    const raw = JSON.parse(fs.readFileSync(cfgFile, "utf8"));
    out.exists = true;
    out.configured_max_tokens = pickFiniteNumber(raw?.providers?.deepseek?.body, "max_tokens");
    out.configured_build_steps = pickFiniteNumber(raw?.agents?.build, "steps");
    out.configured_http_timeout_ms = pickFiniteNumber(raw?.providers?.deepseek?.settings, "timeout");
    out.thinking_type = typeof raw?.providers?.deepseek?.body?.thinking?.type === "string"
      ? raw.providers.deepseek.body.thinking.type
      : null;
  } catch {
    // Non-fatal
  }
  return out;
}

const SAFE_ID_RE = /^[A-Za-z0-9._-]{1,64}$/;
const SAFE_SUBTASK_RE = /^[A-Za-z0-9._-]{1,32}$/;

function pickFiniteNumber(obj, key) {
  if (!obj || typeof obj !== "object") return null;
  if (!Object.prototype.hasOwnProperty.call(obj, key)) return null;
  const v = obj[key];
  return typeof v === "number" && Number.isFinite(v) ? v : null;
}

function getSystemForbiddenExact() {
  const home = process.env.USERPROFILE || os.homedir();
  const sysRoot = process.env.SystemRoot || "C:\\Windows";
  return [
    home,
    sysRoot,
    DEFAULT_TOOL_ROOT,
    path.win32.join(DEFAULT_TOOL_ROOT, "验收"),
    "F:\\Codex",
    "F:\\Codex\\Projects",
    "G:\\Codex",
    "G:\\Codex\\Projects",
  ].filter(Boolean);
}

function getSystemForbiddenTrees() {
  const home = process.env.USERPROFILE || os.homedir();
  const sysRoot = process.env.SystemRoot || "C:\\Windows";
  return [
    path.win32.join(DEFAULT_TOOL_ROOT, "runs"),
    path.win32.join(DEFAULT_TOOL_ROOT, "logs"),
    path.win32.join(DEFAULT_TOOL_ROOT, "metrics"),
    path.win32.join(DEFAULT_TOOL_ROOT, "deepseek-mcp"),
    path.win32.join(DEFAULT_TOOL_ROOT, "backups"),
    "F:\\Codex\\Projects\\OpenCode-Delegate-MCP",
    "F:\\Codex\\Projects\\OpenCode-DeepSeek",
    path.win32.join(home, ".codex"),
    path.win32.join(home, ".gemini"),
    sysRoot,
    "C:\\Program Files",
    "C:\\Program Files (x86)",
    "C:\\ProgramData",
  ].filter(Boolean);
}

export function isDriveRootPath(p) {
  if (typeof p !== "string") return false;
  return /^[A-Za-z]:\\*$/.test(p.trim());
}

export function normWin(p) {
  const resolved = path.win32.resolve(p);
  if (isDriveRootPath(resolved)) {
    return resolved.slice(0, 2).toLowerCase() + "\\";
  }
  return resolved.replace(/\\+$/, "").toLowerCase();
}

export function safeRealpath(p) {
  const raw = fs.realpathSync.native ? fs.realpathSync.native(p) : fs.realpathSync(p);
  if (raw.startsWith("\\\\?\\") && /^[A-Za-z]:\\/.test(raw.slice(4))) {
    return raw.slice(4);
  }
  return raw;
}

export function isFullWindowsAbsPath(p) {
  if (typeof p !== "string") return false;
  const trimmed = p.trim();
  if (!trimmed || trimmed !== p || trimmed.includes("\0")) return false;
  if (trimmed.startsWith("\\\\")) return false;
  if (!/^[A-Za-z]:\\/.test(trimmed)) return false;
  return true;
}

export function isInsideDir(childCanon, parentCanon) {
  const c = normWin(childCanon);
  const p = normWin(parentCanon);
  if (c === p) return true;
  if (p.endsWith("\\")) return c.startsWith(p);
  return c.startsWith(p + "\\");
}

export function loadAllowedRootsPolicy(opts = {}) {
  const policyFile =
    opts.allowedRootsFile ??
    process.env.MULTI_AGENT_ALLOWED_ROOTS_FILE ??
    DEFAULT_ALLOWED_ROOTS_FILE;

  let fileAllowed = null;
  let fileForbiddenExact = [];
  if (policyFile && fs.existsSync(policyFile)) {
    const raw = JSON.parse(fs.readFileSync(policyFile, "utf8"));
    if (Array.isArray(raw.allowed_roots)) fileAllowed = raw.allowed_roots;
    if (Array.isArray(raw.forbidden_exact_roots)) fileForbiddenExact = raw.forbidden_exact_roots;
  }

  const allowedRoots = Array.isArray(opts.allowedRoots) ? opts.allowedRoots : fileAllowed;
  const forbiddenExact = [
    ...getSystemForbiddenExact(),
    ...fileForbiddenExact,
    ...(opts.forbiddenExact ?? []),
  ];
  const forbiddenTrees = [...getSystemForbiddenTrees(), ...(opts.forbiddenTrees ?? [])];

  return { allowedRoots, forbiddenExact, forbiddenTrees };
}

export function validateDirectory(rawDir, opts = {}) {
  if (typeof rawDir !== "string" || !rawDir.trim()) {
    return {
      ok: false,
      error_code: "validation_rejected",
      error: "directory is required and must be a non-empty full Windows absolute path.",
    };
  }
  if (!isFullWindowsAbsPath(rawDir)) {
    return {
      ok: false,
      error_code: "validation_rejected",
      error: `directory must be a full Windows drive absolute path (e.g. F:\\Codex\\Projects\\proj), rejected: '${rawDir}'.`,
    };
  }
  if (isDriveRootPath(rawDir) || isDriveRootPath(path.win32.resolve(rawDir))) {
    return {
      ok: false,
      error_code: "validation_rejected",
      error: `drive root directory is forbidden: '${rawDir}'.`,
    };
  }
  if (!fs.existsSync(rawDir)) {
    return { ok: false, error_code: "validation_rejected", error: `directory does not exist: '${rawDir}'.` };
  }
  let stat;
  try {
    stat = fs.statSync(rawDir);
  } catch (err) {
    return { ok: false, error_code: "validation_rejected", error: `cannot stat directory: ${err.code || "ERR"}` };
  }
  if (!stat.isDirectory()) {
    return { ok: false, error_code: "validation_rejected", error: `directory path is not a folder: '${rawDir}'.` };
  }

  let canonical;
  try {
    canonical = safeRealpath(rawDir);
  } catch (err) {
    return { ok: false, error_code: "validation_rejected", error: `cannot resolve canonical directory: ${err.code || "ERR"}` };
  }

  if (isDriveRootPath(canonical)) {
    return { ok: false, error_code: "validation_rejected", error: `resolved drive root directory is forbidden: '${canonical}'.` };
  }

  let policy;
  try {
    policy = loadAllowedRootsPolicy(opts);
  } catch {
    return { ok: false, error_code: "validation_rejected", error: "failed to load allowed-roots policy." };
  }

  const canonNorm = normWin(canonical);
  for (const exact of policy.forbiddenExact) {
    if (canonNorm === normWin(exact)) {
      return { ok: false, error_code: "validation_rejected", error: `directory '${canonical}' is a forbidden root/collection folder.` };
    }
  }
  for (const tree of policy.forbiddenTrees) {
    if (isInsideDir(canonical, tree)) {
      return { ok: false, error_code: "validation_rejected", error: `directory '${canonical}' is inside forbidden path '${tree}'.` };
    }
  }

  if (!Array.isArray(policy.allowedRoots) || policy.allowedRoots.length === 0) {
    return { ok: false, error_code: "validation_rejected", error: "allowed_roots policy is missing or empty." };
  }
  const permitted = policy.allowedRoots.some((root) => {
    if (typeof root !== "string" || !isFullWindowsAbsPath(root) || isDriveRootPath(root)) return false;
    const canonRoot = fs.existsSync(root) ? safeRealpath(root) : path.win32.resolve(root);
    return isInsideDir(canonical, canonRoot) && normWin(canonical) !== normWin(canonRoot);
  });
  if (!permitted) {
    return {
      ok: false,
      error_code: "validation_rejected",
      error: `directory '${canonical}' is outside authorized project roots (see allowed-roots.json).`,
    };
  }

  return { ok: true, directory: canonical };
}

export function validateFiles(files, canonicalDir) {
  if (files === undefined || files === null) {
    return { ok: true, files: [] };
  }
  if (!Array.isArray(files)) {
    return { ok: false, error_code: "validation_rejected", error: "files must be an array of file paths." };
  }
  const resolvedList = [];
  for (const raw of files) {
    if (typeof raw !== "string" || !raw.trim() || raw.includes("\0")) {
      return { ok: false, error_code: "validation_rejected", error: "invalid attachment path in files[]." };
    }
    let candidate;
    if (isFullWindowsAbsPath(raw)) {
      candidate = raw;
    } else if (/^[A-Za-z]:/.test(raw) || raw.startsWith("\\") || raw.startsWith("/")) {
      return { ok: false, error_code: "validation_rejected", error: `attachment path must be project-relative or full absolute: '${raw}'.` };
    } else {
      candidate = path.win32.resolve(canonicalDir, raw);
    }

    if (!fs.existsSync(candidate)) {
      return { ok: false, error_code: "validation_rejected", error: `attachment file does not exist: '${raw}'.` };
    }
    let stat;
    try {
      stat = fs.statSync(candidate);
    } catch {
      return { ok: false, error_code: "validation_rejected", error: `cannot stat attachment: '${raw}'.` };
    }
    if (!stat.isFile()) {
      return { ok: false, error_code: "validation_rejected", error: `attachment is not a regular file: '${raw}'.` };
    }

    let canonFile;
    try {
      canonFile = safeRealpath(candidate);
    } catch {
      return { ok: false, error_code: "validation_rejected", error: `cannot resolve canonical attachment path: '${raw}'.` };
    }
    if (!isInsideDir(canonFile, canonicalDir)) {
      return {
        ok: false,
        error_code: "validation_rejected",
        error: `attachment '${raw}' resolves outside target directory.`,
      };
    }
    resolvedList.push(canonFile);
  }
  return { ok: true, files: resolvedList };
}

export function validateSafeId(val, fieldName, regex = SAFE_ID_RE) {
  if (typeof val !== "string" || !regex.test(val)) {
    return {
      ok: false,
      error_code: "validation_rejected",
      error: `${fieldName} must match ${regex.toString()} (no prose or sensitive text).`,
    };
  }
  return { ok: true, value: val };
}

export function validateDelegateArgs(args = {}, opts = {}) {
  if (!args || typeof args !== "object") {
    return { ok: false, error_code: "validation_rejected", error: "arguments object is required." };
  }

  if (args.scope !== undefined && args.task === undefined) {
    return { ok: false, error_code: "validation_rejected", error: "use 'task' instead of 'scope'." };
  }
  if (typeof args.task !== "string" || !args.task.trim()) {
    return { ok: false, error_code: "validation_rejected", error: "task is required and must be a non-empty string." };
  }

  if (args.profile !== undefined && args.profile !== null && String(args.profile).length > 0) {
    return { ok: false, error_code: "validation_rejected", error: "profile is disabled; model is strictly locked to deepseek/deepseek-v4-pro." };
  }
  if (args.model !== undefined && args.model !== null) {
    if (typeof args.model !== "string" || args.model.trim() !== LOCKED_MODEL) {
      return {
        ok: false,
        error_code: "validation_rejected",
        error: `model '${String(args.model)}' is rejected. Only '${LOCKED_MODEL}' is allowed (no downgrade).`,
      };
    }
  }

  if (args.session !== undefined && args.session !== null && String(args.session).trim().length > 0) {
    return { ok: false, error_code: "validation_rejected", error: "session reuse is forbidden to guarantee strict cross-project isolation." };
  }
  if (args.continue_session === true) {
    return { ok: false, error_code: "validation_rejected", error: "continue_session=true is forbidden to guarantee strict cross-project isolation." };
  }
  if (args.auto_approve === true) {
    return { ok: false, error_code: "validation_rejected", error: "auto_approve=true is forbidden; leave auto_approve=false." };
  }

  // P0-3: Require explicit unified task_id & attempt_id in global collaboration mode
  const requireTaskId = opts.requireTaskId !== false;
  let taskId;
  if (args.task_id !== undefined && args.task_id !== null && String(args.task_id).length > 0) {
    const idCheck = validateSafeId(String(args.task_id), "task_id");
    if (!idCheck.ok) return idCheck;
    taskId = idCheck.value;
  } else if (requireTaskId) {
    return {
      ok: false,
      error_code: "validation_rejected",
      error: "task_id is required in global collaboration mode (never silently mint a new task_id).",
    };
  } else {
    taskId = `ds-${Date.now()}-${crypto.randomBytes(3).toString("hex")}`;
  }

  let attemptId;
  if (args.attempt_id !== undefined && args.attempt_id !== null && String(args.attempt_id).length > 0) {
    const attStr = String(args.attempt_id);
    if (!/^[1-9][0-9]{0,1}$/.test(attStr)) {
      return { ok: false, error_code: "validation_rejected", error: "attempt_id must be a positive integer (1..99)." };
    }
    attemptId = attStr;
  } else if (requireTaskId) {
    return {
      ok: false,
      error_code: "validation_rejected",
      error: "attempt_id is required in global collaboration mode (positive integer 1..99).",
    };
  } else {
    attemptId = "1";
  }

  let subtaskId = "default";
  if (args.subtask_id !== undefined && args.subtask_id !== null && String(args.subtask_id).length > 0) {
    const subCheck = validateSafeId(String(args.subtask_id), "subtask_id", SAFE_SUBTASK_RE);
    if (!subCheck.ok) return subCheck;
    subtaskId = subCheck.value;
  }

  const dirCheck = validateDirectory(args.directory, opts);
  if (!dirCheck.ok) return dirCheck;

  const filesCheck = validateFiles(args.files, dirCheck.directory);
  if (!filesCheck.ok) return filesCheck;

  const responseFormat = args.response_format ?? "json";
  if (responseFormat !== "json" && responseFormat !== "markdown") {
    return { ok: false, error_code: "validation_rejected", error: `unsupported response_format '${responseFormat}'.` };
  }

  return {
    ok: true,
    validated: {
      task: args.task,
      directory: dirCheck.directory,
      model: LOCKED_MODEL,
      agent: typeof args.agent === "string" && args.agent.trim() ? args.agent.trim() : "build",
      variant: typeof args.variant === "string" && args.variant.trim() ? args.variant.trim() : undefined,
      files: filesCheck.files,
      autoApprove: false,
      responseFormat,
      taskId,
      attemptId,
      subtaskId,
    },
  };
}

export function extractModelFromSessionExport(exportedJson, configuredBuildSteps = 20) {
  if (!exportedJson || typeof exportedJson !== "object") {
    return {
      actualModel: "unknown",
      modelsObserved: [],
      evidence: "unverified_empty_export",
      sessionDirectory: null,
      rawUsage: null,
      assistantTurns: null,
      lengthTruncations: null,
      hitStepLimit: false,
    };
  }
  const models = new Set();
  const addModel = (m) => {
    if (!m || typeof m !== "object") return;
    const provider = typeof m.providerID === "string" ? m.providerID.trim() : "";
    const id = typeof m.id === "string" ? m.id.trim() : "";
    if (provider && id) models.add(`${provider}/${id}`);
    else if (id) models.add(id);
  };

  addModel(exportedJson.info?.model);
  let assistantTurns = 0;
  let lengthTruncations = 0;
  if (Array.isArray(exportedJson.messages)) {
    for (const msg of exportedJson.messages) {
      if (msg?.type === "assistant") {
        assistantTurns++;
        addModel(msg.model);
        if (msg.finish === "length") lengthTruncations++;
      }
    }
  }
  const hitStepLimit =
    typeof configuredBuildSteps === "number" &&
    configuredBuildSteps > 0 &&
    assistantTurns >= configuredBuildSteps;

  const sessionDirectory =
    typeof exportedJson.info?.location?.directory === "string" && exportedJson.info.location.directory.trim()
      ? exportedJson.info.location.directory.trim()
      : null;

  // Preserve independent raw usage field presence from OpenCode session export (P0-2)
  let rawUsage = null;
  const info = exportedJson.info;
  if (info && typeof info === "object") {
    const hasTokensObj = info.tokens && typeof info.tokens === "object";
    const hasCostProp = Object.prototype.hasOwnProperty.call(info, "cost");
    if (hasTokensObj || hasCostProp) {
      rawUsage = {
        source: "opencode_session_export",
        uncached_input_tokens: hasTokensObj ? pickFiniteNumber(info.tokens, "input") : null,
        cached_input_tokens: hasTokensObj ? pickFiniteNumber(info.tokens?.cache, "read") : null,
        cache_write_tokens: hasTokensObj ? pickFiniteNumber(info.tokens?.cache, "write") : null,
        output_tokens: hasTokensObj ? pickFiniteNumber(info.tokens, "output") : null,
        reasoning_tokens: hasTokensObj ? pickFiniteNumber(info.tokens, "reasoning") : null,
        cost_amount: hasCostProp ? pickFiniteNumber(info, "cost") : null,
      };
    }
  }

  if (models.size === 0) {
    return {
      actualModel: "unknown",
      modelsObserved: [],
      evidence: "unverified_no_model_in_export",
      sessionDirectory,
      rawUsage,
      assistantTurns,
      lengthTruncations,
      hitStepLimit,
    };
  }
  const list = [...models];
  return {
    actualModel: list.length === 1 ? list[0] : list.join(","),
    modelsObserved: list,
    evidence: "opencode_session_export",
    sessionDirectory,
    rawUsage,
    assistantTurns,
    lengthTruncations,
    hitStepLimit,
  };
}

export function verifySessionModelLocal(
  opencodeBin,
  sessionId,
  timeoutMs = SESSION_EXPORT_TIMEOUT_MS,
  configuredBuildSteps = 20
) {
  if (!sessionId) {
    return {
      actualModel: "unknown",
      modelsObserved: [],
      evidence: "unverified_no_session_id",
      sessionDirectory: null,
      rawUsage: null,
      assistantTurns: null,
      lengthTruncations: null,
      hitStepLimit: false,
    };
  }
  // Strip DEEPSEEK_API_KEY during read-only session export so --standalone can never spend quota auto-resuming old sessions
  const exportEnv = { ...process.env };
  delete exportEnv.DEEPSEEK_API_KEY;
  const res = spawnSync(opencodeBin, ["session", "export", "--standalone", sessionId], {
    encoding: "utf8",
    timeout: timeoutMs,
    windowsHide: true,
    env: exportEnv,
  });
  if (res.error?.code === "ETIMEDOUT") {
    return {
      actualModel: "unknown",
      modelsObserved: [],
      evidence: "unverified_export_timeout",
      sessionDirectory: null,
      rawUsage: null,
      assistantTurns: null,
      lengthTruncations: null,
      hitStepLimit: false,
    };
  }
  if (res.status !== 0 || !res.stdout?.trim()) {
    return {
      actualModel: "unknown",
      modelsObserved: [],
      evidence: "unverified_export_failed",
      sessionDirectory: null,
      rawUsage: null,
      assistantTurns: null,
      lengthTruncations: null,
      hitStepLimit: false,
    };
  }
  try {
    const parsed = JSON.parse(res.stdout);
    return extractModelFromSessionExport(parsed, configuredBuildSteps);
  } catch {
    return {
      actualModel: "unknown",
      modelsObserved: [],
      evidence: "unverified_export_parse_error",
      sessionDirectory: null,
      rawUsage: null,
      assistantTurns: null,
      lengthTruncations: null,
      hitStepLimit: false,
    };
  }
}

/**
 * Resolve each usage field independently (P0-2).
 * Never infers 0 for a missing field; never lets OpenCodeBackend's default 0 mask missing cost.
 */
export function resolveIndependentUsage(backendUsage, rawExportUsage, execOk) {
  let uncachedIn = null;
  let cachedIn = null;
  let cacheWrite = null;
  let outputTokens = null;
  let reasoningTokens = null;
  let costAmount = null;
  let usageSource = "unknown";
  let costSource = "unknown";

  if (rawExportUsage && typeof rawExportUsage === "object") {
    uncachedIn = rawExportUsage.uncached_input_tokens ?? null;
    cachedIn = rawExportUsage.cached_input_tokens ?? null;
    cacheWrite = rawExportUsage.cache_write_tokens ?? null;
    outputTokens = rawExportUsage.output_tokens ?? null;
    reasoningTokens = rawExportUsage.reasoning_tokens ?? null;
    costAmount = rawExportUsage.cost_amount ?? null;
    usageSource = rawExportUsage.source || "opencode_session_export";
    costSource = costAmount !== null ? usageSource : "unknown_missing_in_export";
  } else if (backendUsage && typeof backendUsage === "object") {
    // Backend (OpenCodeBackend) coerces missing fields to 0 in emptyUsage().
    // Preserve explicit field absence (undefined/null -> null); on failed runs with all-0, treat as unknown (null).
    const bIn = pickFiniteNumber(backendUsage, "inputTokens");
    const bCacheR = pickFiniteNumber(backendUsage, "cacheReadTokens");
    const bCacheW = pickFiniteNumber(backendUsage, "cacheWriteTokens");
    const bOut = pickFiniteNumber(backendUsage, "outputTokens");
    const bReas = pickFiniteNumber(backendUsage, "reasoningTokens");
    const bCost = pickFiniteNumber(backendUsage, "cost");
    const allZero =
      (bIn === null || bIn === 0) &&
      (bCacheR === null || bCacheR === 0) &&
      (bOut === null || bOut === 0) &&
      (bCost === null || bCost === 0);

    if (!allZero || execOk) {
      if (!allZero) {
        uncachedIn = bIn;
        cachedIn = bCacheR;
        cacheWrite = bCacheW;
        outputTokens = bOut;
        reasoningTokens = bReas;
        usageSource = "backend_usage_no_export";
      }
      // Because OpenCodeBackend defaults missing cost to 0, a 0 without raw export evidence is ambiguous -> null
      if (bCost !== null && bCost > 0) {
        costAmount = bCost;
        costSource = "backend_usage_nonzero";
      } else {
        costAmount = null;
        costSource = "unknown_backend_zero_ambiguous";
      }
    }
  }

  // Weighted tokens ONLY when all 3 required inputs are known (non-null)
  const weightedTokens =
    uncachedIn !== null && cachedIn !== null && outputTokens !== null
      ? Math.round(uncachedIn + cachedIn * 0.1 + outputTokens * 4)
      : null;

  return {
    uncached_input_tokens: uncachedIn,
    cached_input_tokens: cachedIn,
    cache_write_tokens: cacheWrite,
    output_tokens: outputTokens,
    reasoning_tokens: reasoningTokens,
    weighted_tokens: weightedTokens,
    usage_source: usageSource,
    cost_amount: costAmount,
    cost_currency: costAmount !== null ? "unconfirmed_provider_unit" : "unknown",
    cost_unit: "opencode_reported_cost",
    cost_source: costSource,
  };
}

export function evaluateVerification(evidenceInfo, requestedCanonDir) {
  const actualModel = evidenceInfo?.actualModel ?? "unknown";
  const modelsObserved = Array.isArray(evidenceInfo?.modelsObserved) ? evidenceInfo.modelsObserved : [];
  const rawSessionDir = evidenceInfo?.sessionDirectory ?? null;

  if (actualModel !== "unknown") {
    const mismatch =
      modelsObserved.length > 0
        ? modelsObserved.some((m) => m !== LOCKED_MODEL)
        : actualModel !== LOCKED_MODEL;
    if (mismatch) {
      return {
        verification_status: "failed",
        error_code: "model_mismatch",
        error: `Actual model mismatch: requested '${LOCKED_MODEL}', observed '${actualModel}'.`,
        actualModel,
        canonicalSessionDir: null,
        auto_accept_allowed: false,
        auto_retry_allowed: false,
      };
    }
  }

  let canonicalSessionDir = null;
  if (rawSessionDir) {
    if (!isFullWindowsAbsPath(rawSessionDir) || isDriveRootPath(rawSessionDir)) {
      return {
        verification_status: "failed",
        error_code: "directory_mismatch",
        error: `Session directory is invalid or drive root: '${rawSessionDir}'.`,
        actualModel,
        canonicalSessionDir: null,
        auto_accept_allowed: false,
        auto_retry_allowed: false,
      };
    }
    try {
      canonicalSessionDir = fs.existsSync(rawSessionDir) ? safeRealpath(rawSessionDir) : path.win32.resolve(rawSessionDir);
    } catch {
      canonicalSessionDir = path.win32.resolve(rawSessionDir);
    }
    if (normWin(canonicalSessionDir) !== normWin(requestedCanonDir)) {
      return {
        verification_status: "failed",
        error_code: "directory_mismatch",
        error: `Session directory mismatch: requested '${requestedCanonDir}', observed '${canonicalSessionDir}'.`,
        actualModel,
        canonicalSessionDir,
        auto_accept_allowed: false,
        auto_retry_allowed: false,
      };
    }
  }

  if (actualModel === "unknown") {
    return {
      verification_status: "unverified",
      error_code: "model_unverified",
      error: "Actual model could not be verified (unknown); automatic acceptance and automatic retry are blocked.",
      actualModel: "unknown",
      canonicalSessionDir,
      auto_accept_allowed: false,
      auto_retry_allowed: false,
    };
  }
  if (!canonicalSessionDir) {
    return {
      verification_status: "unverified",
      error_code: "directory_unverified",
      error: "Session working directory could not be verified; automatic acceptance and automatic retry are blocked.",
      actualModel,
      canonicalSessionDir: null,
      auto_accept_allowed: false,
      auto_retry_allowed: false,
    };
  }

  return {
    verification_status: "verified",
    error_code: "none",
    error: null,
    actualModel,
    canonicalSessionDir,
    auto_accept_allowed: true,
    auto_retry_allowed: false,
  };
}

export function hashProjectDir(dir) {
  return crypto.createHash("sha256").update(normWin(dir)).digest("hex").slice(0, 12);
}

export function appendLedgerEntry(entry, ledgerPath = DEFAULT_LEDGER_PATH) {
  if (!ledgerPath) return;
  try {
    fs.mkdirSync(path.dirname(ledgerPath), { recursive: true });
    fs.appendFileSync(ledgerPath, JSON.stringify(entry) + "\n", "utf8");
  } catch {
    // Non-fatal
  }
}

export async function executeValidatedDelegate(args, deps) {
  const {
    backend,
    opencodeBin,
    timeoutMs = 300_000,
    sessionExportTimeoutMs = SESSION_EXPORT_TIMEOUT_MS,
    verifySessionModel = verifySessionModelLocal,
    ledgerPath = DEFAULT_LEDGER_PATH,
    validationOpts = {},
  } = deps;

  const check = validateDelegateArgs(args, validationOpts);
  if (!check.ok) {
    return {
      ok: false,
      validation_failed: true,
      verification_status: "failed",
      auto_accept_allowed: false,
      auto_retry_allowed: false,
      error_code: check.error_code ?? "validation_rejected",
      requested_model: LOCKED_MODEL,
      actual_model: "none",
      model_evidence: "rejected_before_spawn",
      error: check.error,
    };
  }

  const v = check.validated;
  const req = {
    task: v.task,
    directory: v.directory,
    model: LOCKED_MODEL,
    agent: v.agent,
    variant: v.variant,
    files: v.files.length > 0 ? v.files : undefined,
    autoApprove: false,
    timeoutMs,
    bin: opencodeBin,
  };

  const proCfg = readOpencodeProConfig(deps.opencodeConfigDir ?? DEFAULT_OPENCODE_CONFIG_DIR);
  const configuredBuildSteps = deps.configuredBuildSteps ?? proCfg.configured_build_steps ?? 20;

  const startedAt = new Date().toISOString();
  const eventId = `ev-${Date.now()}-${crypto.randomBytes(4).toString("hex")}`;
  const res = await backend.run(req);

  const evidenceInfo = res.sessionId
    ? await verifySessionModel(opencodeBin, res.sessionId, sessionExportTimeoutMs, configuredBuildSteps)
    : {
        actualModel: "unknown",
        modelsObserved: [],
        evidence: "unverified_no_session_id",
        sessionDirectory: null,
        rawUsage: null,
        assistantTurns: null,
        lengthTruncations: null,
        hitStepLimit: false,
      };

  const ver = evaluateVerification(evidenceInfo, v.directory);

  let ok = Boolean(res.ok) && ver.verification_status === "verified";
  let errorCode = "none";
  let error = res.error ?? null;

  if (!res.ok) {
    errorCode = /timed out/i.test(String(res.error || "")) ? "timeout" : "process_failed";
  }
  if (ver.verification_status === "failed") {
    ok = false;
    errorCode = ver.error_code;
    error = ver.error;
  } else if (ver.verification_status === "unverified") {
    ok = false;
    if (errorCode === "none") errorCode = ver.error_code;
    if (!error) error = ver.error;
  }

  const usage = resolveIndependentUsage(res.usage, evidenceInfo.rawUsage, Boolean(res.ok));

  const assistantTurns = typeof evidenceInfo?.assistantTurns === "number" ? evidenceInfo.assistantTurns : null;
  const lengthTruncations = typeof evidenceInfo?.lengthTruncations === "number" ? evidenceInfo.lengthTruncations : null;
  const hitStepLimit = Boolean(evidenceInfo?.hitStepLimit);

  const structured = {
    ok,
    execution_ok: Boolean(res.ok),
    verification_status: ver.verification_status,
    auto_accept_allowed: ok && ver.auto_accept_allowed,
    auto_retry_allowed: false,
    error_code: errorCode,
    event_id: eventId,
    task_id: v.taskId,
    subtask_id: v.subtaskId,
    attempt_id: v.attemptId,
    requested_model: LOCKED_MODEL,
    actual_model: ver.actualModel,
    model_evidence: evidenceInfo.evidence,
    model: ver.actualModel,
    directory: v.directory,
    session_directory: ver.canonicalSessionDir,
    session_id: res.sessionId ?? null,
    assistant_turns: assistantTurns,
    length_truncations: lengthTruncations,
    hit_step_limit: hitStepLimit,
    result: res.text ?? "",
    ...(error ? { error } : {}),
    usage,
    actions: res.actions ?? [],
    duration_ms: res.durationMs ?? 0,
  };

  appendLedgerEntry(
    {
      event_id: eventId,
      ts: startedAt,
      task_id: v.taskId,
      subtask_id: v.subtaskId,
      attempt_id: v.attemptId,
      project_hash: hashProjectDir(v.directory),
      executor: "deepseek-v4-pro",
      mode: "delegate",
      trigger_reason: "delegated",
      ok,
      verification_status: ver.verification_status,
      requested_model: LOCKED_MODEL,
      actual_model: ver.actualModel,
      model_evidence: evidenceInfo.evidence,
      uncached_input_tokens: usage.uncached_input_tokens,
      cached_input_tokens: usage.cached_input_tokens,
      output_tokens: usage.output_tokens,
      reasoning_tokens: usage.reasoning_tokens,
      weighted_tokens: usage.weighted_tokens,
      usage_source: usage.usage_source,
      tool_turns: Array.isArray(res.actions) ? res.actions.length : null,
      assistant_turns: assistantTurns,
      length_truncations: lengthTruncations,
      hit_step_limit: hitStepLimit,
      duration_s: typeof res.durationMs === "number" ? Math.round((res.durationMs / 1000) * 10) / 10 : null,
      cost_amount: usage.cost_amount,
      cost_currency: usage.cost_currency,
      cost_unit: usage.cost_unit,
      cost_source: usage.cost_source,
      rework: Number(v.attemptId) > 1,
      accepted: null,
      error_code: errorCode,
    },
    ledgerPath
  );

  return structured;
}

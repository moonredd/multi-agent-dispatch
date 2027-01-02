import path from "node:path";
import { spawnSync } from "node:child_process";

const ocRoot = "F:/Codex/Projects/OpenCode-DeepSeek";
const toolRoot = "F:/Codex/Projects/多agent协作/协作工具";

const nativeEnv = { ...process.env };
for (const name of Object.keys(nativeEnv)) {
  if (name.toLowerCase() === "psmodulepath") delete nativeEnv[name];
}

// Credential flows only over a private parent/child pipe and process env; never logged.
const keyLoad = spawnSync(
  path.join(process.env.SystemRoot || "C:/Windows", "System32/WindowsPowerShell/v1.0/powershell.exe"),
  [
    "-NoLogo",
    "-NoProfile",
    "-NonInteractive",
    "-Command",
    "$ErrorActionPreference='Stop'; try { . 'F:/Codex/Projects/OpenCode-DeepSeek/Set-OpenCodeEnvironment.ps1' -WithKey; [Console]::Out.Write($env:DEEPSEEK_API_KEY) } catch { [Console]::Error.Write($_.Exception.GetType().Name); exit 1 }",
  ],
  {
    windowsHide: true,
    encoding: "utf8",
    timeout: 15000,
    stdio: ["ignore", "pipe", "pipe"],
    env: nativeEnv,
  }
);

if (keyLoad.status !== 0 || !keyLoad.stdout?.trim()) {
  const type = /^[A-Za-z0-9]+$/.test(keyLoad.stderr?.trim() || "")
    ? keyLoad.stderr.trim()
    : "unavailable";
  console.error(
    `Unable to load encrypted credential: status=${keyLoad.status}, code=${keyLoad.error?.code || "none"}, type=${type}`
  );
  process.exit(1);
}

process.env.DEEPSEEK_API_KEY = keyLoad.stdout.trim();
keyLoad.stdout = "";

process.env.XDG_CONFIG_HOME = path.join(toolRoot, "deepseek-mcp/opencode-config");
for (const [name, relative] of Object.entries({
  XDG_DATA_HOME: "data",
  XDG_CACHE_HOME: "cache",
  XDG_STATE_HOME: "state",
  TEMP: "tmp",
  TMP: "tmp",
})) {
  process.env[name] = path.join(ocRoot, relative);
}
process.env.OPENCODE_DB = path.join(ocRoot, "data/opencode/opencode.db");

// Default to sanitized metrics only; set ANTIGRAVITY_DEEPSEEK_SAVE_RAW_LOGS=1 to opt into raw OpenCode logs.
if (process.env.ANTIGRAVITY_DEEPSEEK_SAVE_RAW_LOGS === "1") {
  process.env.OPENCODE_DELEGATE_LOG_DIR = path.join(toolRoot, "logs/deepseek");
} else {
  delete process.env.OPENCODE_DELEGATE_LOG_DIR;
}

const { startStdioServer } = await import("./server.mjs");
await startStdioServer();

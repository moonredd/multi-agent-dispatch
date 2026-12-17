---
name: opencode-deepseek
description: Use when the user asks to delegate work to DeepSeek V4 Pro / OpenCode, says "交给 DeepSeek" or "让 DeepSeek 处理", or invokes $opencode-deepseek. Not for general questions about those products.
---

# DeepSeek V4 Pro Delegation (Antigravity V3.1)

Use the standalone `multi-agent-dispatch` plugin's hard-guarded MCP server for the user's current project. All DeepSeek calls are strictly locked to `deepseek/deepseek-v4-pro` (including tests, retries, and rework). Follow V3.1 soft budgets (`S/M/L/XL`) and tiered delivery QA (`Low/Medium/High` risk, see `dispatch-tiers.md` on demand).

## Preferred route: guarded MCP (`multi-agent-dispatch_opencode_delegate`)

- Discover and call `delegate_task` on MCP server `multi-agent-dispatch_opencode_delegate`.
- Required parameters in global collaboration mode (server hard-rejects missing `task_id`/`attempt_id`):
  - `directory`: exact full Windows absolute path inside `allowed-roots.json` (never drive roots, user home, system/config dirs, collection parents, tool/smoke dirs).
  - `task`: complete, merged brief (merge same-module/same-context/same-acceptance work unless dependency, parallelism, timeout, risk, or quality requires splitting).
  - `task_id`: unified safe task ID (`^[A-Za-z0-9._-]{1,64}$`, no prose/secrets) reused across the entire user request.
  - `attempt_id`: positive integer (`1..99`) for this subtask attempt.
  - `subtask_id` (optional): safe ID (`^[A-Za-z0-9._-]{1,32}$`) when running parallel independent subtasks so they are not misclassified as rework.
  - `model`: `"deepseek/deepseek-v4-pro"` (server hard-rejects any other model or `profile`).
  - `auto_approve`: `false` (`true` is rejected).
  - `response_format`: `"json"`.
  - NEVER pass `session` or `continue_session` (server rejects them).
- **Write-only / local-test protocol**: Instruct DeepSeek to perform file reads/edits only and skip approval-gated shell commands; run build/tests locally in Antigravity afterwards. On clear implementation errors, send at most 1 targeted rework containing only the failure details, relevant code, expected behavior, and acceptance criteria.
- **Strict verification**: Check `ok`, `verification_status` (`verified`/`unverified`/`failed`), `actual_model`, `session_directory`, and inspect real file diffs locally.
  - If `verification_status` is `unverified` or `actual_model` is `unknown`, **block automatic acceptance and block automatic retry**.
  - If `actual_model` or `session_directory` mismatches, fail immediately and report — never downgrade or auto-escalate to Codex.
  - Report DeepSeek cost with its explicit currency/unit/source (`null` / unknown must never be reported as 0).

## Fallback CLI route (standalone manual use when Antigravity MCP is unavailable)

Do **not** use the legacy `F:\Codex\Projects\OpenCode-DeepSeek\OpenCode.ps1` (which hardcodes `deepseek-flash`). Use the dedicated Pro fallback launcher instead (auto-generates `TaskId` only if omitted in standalone manual use):

```powershell
powershell -NoProfile -File "F:\Codex\Projects\多agent协作\协作工具\OpenCode-Pro.ps1" `
  -WorkingDirectory "<full absolute project path>" `
  -Task "<bounded task>" `
  -TaskId "<safe-task-id>"
```

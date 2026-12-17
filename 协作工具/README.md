# 三方协作工具（Antigravity 总工程师 + DeepSeek V4 Pro + Codex）

本目录仅存放协作工具、账本、备份与验收样例。**日常任务必须传入当次目标项目的完整绝对路径。**

---

## 一、组件清单

| 组件 | 位置 | 说明 |
|---|---|---|
| 独立插件 | `%USERPROFILE%\.gemini\config\plugins\multi-agent-dispatch\`（V3.1） | 打包 `plugin.json`、`mcp_config.json`、精简常驻规则 `rules\multi-agent-dispatch.md`、按需分级细则 `rules\dispatch-tiers.md`（低/中/高风险验收与 S/M/L/XL 软预算）及 `skills\opencode-deepseek\SKILL.md`，可在设置中一键启停 |
| 授权根目录配置 | `协作工具\allowed-roots.json` | 统一供 DeepSeek MCP、`Invoke-Codex.ps1`、`OpenCode-Pro.ps1` 读取；拒绝所有盘符根目录、系统/配置目录、项目集合目录与工具目录，跨盘新增项目根只需追加一行 |
| DeepSeek 硬校验 MCP | `协作工具\deepseek-mcp\`（`launch.mjs` / `server.mjs` / `validator.mjs` / `test-validator.mjs`） | 复用 `OpenCodeBackend`（不动原项目文件），服务端硬锁 `deepseek/deepseek-v4-pro`、启用 `allowed-roots.json`、校验附件边界、禁止 `profile`/`session`/`auto_approve`，并通过 `opencode session export`（8s 短超时）同步核验 `actual_model` 与规范化 `session_directory`（`unverified` 禁自动验收与自动重跑） |
| DeepSeek Pro 备用 CLI | `协作工具\OpenCode-Pro.ps1` | Antigravity 不可用时的独立备用入口；与 MCP 使用同一目录/模型/目录核验标准，带执行超时与独立 8s 导出超时及有限进程清理 |
| Codex 三模式入口 | `协作工具\Invoke-Codex.ps1` | 支持 `Review` / `Diagnose` / `Implement`（物理路径防目录联接/符号链接重叠），内置按 `task_id` 原子单次调用保护（追加须 `-AllowAdditionalCall -UserApprovalNote`），保留用户配置同时单次禁无关插件/Apps/Node MCP/网页搜索/递归委派 |
| 脱敏用量账本 | `协作工具\metrics\ledger.jsonl` | 无 `project_name`、无原始错误文本、无正文/源码；统一 `event_id` 去重，使用结构化 `error_code` 与 `null` 表示未知用量 |
| 账本统计工具 | `协作工具\Show-Metrics.ps1`、`Record-TaskOutcome.ps1` | 仅明确 `accepted=true` 计入交付成功（无终态记 `pending`）；分开统计 Codex 套餐参考消耗与 DeepSeek 实际费用，输出首通率、返工率、未交付消耗与端到端交付耗时 |
| 历史备份（配置扫描外） | `协作工具\backups\20261217-migration\` | 完整保存迁移前的 `config.json`、`migrated-settings` 原配置与旧全局规则 |

---

## 二、Codex 三模式调用速查

```powershell
# 1. Review（自包含短代码 / 小 diff：禁 Shell，1 轮出结果）
powershell -NoProfile -File "F:\Codex\Projects\多agent协作\协作工具\Invoke-Codex.ps1" `
  -Mode Review -Directory "D:\your-project" -TaskFile "D:\your-project\.task.md" `
  -TriggerReason independent-review -TaskId "t-001"

# 2. Diagnose（跨文件疑难排查：只读，保留按需读文件，默认 medium，复杂问题可 -ReasoningEffort high）
powershell -NoProfile -File "F:\Codex\Projects\多agent协作\协作工具\Invoke-Codex.ps1" `
  -Mode Diagnose -Directory "D:\your-project" -TaskFile "D:\your-project\.task.md" `
  -TriggerReason fast-path-high-risk -ReasoningEffort high -TaskId "t-002"

# 3. Implement（仅限独立工作副本：workspace-write，必传 -ConfirmIsolatedCopy 与 -OriginalDirectory）
powershell -NoProfile -File "F:\Codex\Projects\多agent协作\协作工具\Invoke-Codex.ps1" `
  -Mode Implement -Directory "D:\your-project-copy" -OriginalDirectory "D:\your-project" `
  -ConfirmIsolatedCopy -TaskFile "D:\your-project-copy\.task.md" `
  -TriggerReason user-requested -TaskId "t-003"
```

- **非 ASCII（中文）路径注意**：本机离线验证确认，Codex 的 Windows Elevated Sandbox 在含中文路径下可能将 shell 初始目录回落到 `C:\`（纯 ASCII 路径正常）。脚本会自动在提示头注入目标绝对路径与防相对路径提醒；所有任务仍请提供完整绝对文件路径。
- **单次候选瘦身**：如需对比测试完全跳过 `config.toml` 的效果，可追加 `-IgnoreUserConfig`。

---

## 三、总工程师降级接管与 `handoff.md`

当 Antigravity 额度紧张或暂停时，三条通道保持完全独立：
1. **切回 Codex 桌面版**：原 `~/.codex/config.toml` 未修改，可直接作为总控继续工作；若在 Codex 内调用 DeepSeek，请显式指定 `deepseek/deepseek-v4-pro` 与真实项目绝对路径。
2. **直接命令行调用 DeepSeek V4 Pro**：使用 `OpenCode-Pro.ps1`（勿用硬编码 Flash 的原 `OpenCode.ps1`）：
   ```powershell
   powershell -NoProfile -File "F:\Codex\Projects\多agent协作\协作工具\OpenCode-Pro.ps1" `
     -WorkingDirectory "D:\your-project" -Task "<明确任务与验收标准>"
   ```
3. **按需项目记忆与长任务交接（不批量创建、不自动提交 Git）**：
   - 长期维护且重复打开的项目，可按需在项目根目录建 `.agent\context.md`（控制在 2～4 KB，按需读取，禁止密钥/密码/完整源码，过期及时修正）：
     ```markdown
     # 项目概述
     ## 技术栈
     ## 目录结构
     ## 核心模块与接口
     ## 编译及测试命令
     ## 架构约束
     ## 已验证的重要技术决策
     ## 已解决的特殊问题
     ```
   - 长任务关键节点维护 `.agent\handoff.md`（简单任务免除），支持切换总工程师接管：
     ```markdown
     # 当前任务
     任务 ID：
     当前目标：
     已完成：
     修改文件：
     测试结果：
     待解决问题：
     Codex 已调用次数：
     下一步：
     ```
   - **重要文件写前保护**：外派写任务影响重要文件或存在未提交改动时，先记 `git status` 或文件哈希并保留可恢复副本。

---

## 四、一键启停与完整回滚

- **停用 / 启用插件**：在 Antigravity 插件设置中关闭/开启 `multi-agent-dispatch`（或修改 `%USERPROFILE%\.gemini\config\config.json` 中 `plugins["multi-agent-dispatch"].enabled`）。停用后不影响 `migrated-settings` 中的 `archify` 与 `deeppapernote`。
- **回滚 V3.1 增量修改**：删除 `%USERPROFILE%\.gemini\config\plugins\multi-agent-dispatch\rules\dispatch-tiers.md`，并从 `协作工具\backups\20261217-v3.1\` 覆盖回对应文件。
- **回滚 V3.0 修改**：从 `协作工具\backups\20261217-v3\` 覆盖回对应脚本、`deepseek-mcp\*.mjs` 及插件 `rules`/`skills`。
- **完整撤销三方协作迁移**：
  1. 删除 `%USERPROFILE%\.gemini\config\plugins\multi-agent-dispatch\`。
  2. 从 `协作工具\backups\20261217-migration\` 恢复 `config.json`、`migrated-settings\mcp_config.json` 与 `migrated-settings\skills\opencode-deepseek\`。
  3. 原 `~/.codex/config.toml`、`OpenCode-Delegate-MCP` 与 `OpenCode-DeepSeek` 均未被修改，无需恢复。

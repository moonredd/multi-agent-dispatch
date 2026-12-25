<div align="center">

# Multi-Agent Dispatch

**让 Antigravity 管项目，DeepSeek V4 Pro 写代码，Codex 处理关键难题。**

![版本 V3.1](https://img.shields.io/badge/version-3.1.0-2563eb?style=flat-square)
![Windows x64](https://img.shields.io/badge/Windows-x64-106ebe?style=flat-square)
![PowerShell 5.1](https://img.shields.io/badge/PowerShell-5.1-34495e?style=flat-square)
![MCP stdio](https://img.shields.io/badge/MCP-stdio-087f72?style=flat-square)

[架构图](#architecture) · [安装教程](#install) · [离线自检](#check) · [派工示例](#usage) · [用量统计](#metrics) · [排错](#faq)

</div>

在 Windows 上，你只需向 Antigravity 描述目标。它可以直接改一处文案，把一个模块连同测试交给 DeepSeek，也可以在改动并发逻辑前请 Codex 独立审查。**普通需求默认不调用 Codex，同一需求通过脚本默认最多调用一次。**

> [!IMPORTANT]
> V3.1 包含调度规则、MCP 包装层和本地脚本。完整运行还需要两个外部组件、ChatGPT 登录和 DeepSeek API 密钥。下文提供安装步骤、适配补丁和配置模板。已有环境可直接跳到[离线自检](#check)。

<a id="architecture"></a>
## V3.1 如何分工

[![V3.1 整体架构。Antigravity 分配本地、DeepSeek 或 Codex 任务，按风险验收，通过后交付，失败则定位和复验。](docs/assets/architecture-v3.1.svg)](docs/assets/architecture-v3.1.svg)

**任务等级决定怎样分工，改动风险决定检查多深。** 例如，只改一行管理员权限判断，工作量是 S 级，仍要做高风险验收。

| 任务预算 | 典型需求 | 默认执行路径 | Codex |
| :-- | :-- | :-- | :-- |
| **S** 简单 | 文案、注释、局部修正 | Antigravity 本地完成 | 0 次 |
| **M** 常规 | 单模块功能、普通 Bug、补单测 | Antigravity 直接完成与验收（DeepSeek 默认 0 次，用户点名除外） | 0 次 |
| **L** 复杂 | 多模块改造、成套脚本/画图/长报告 | 先定接口，独立脚本/画图/报告优先派 DeepSeek V4 Pro 并由 Antigravity 亲自检查验收，互不依赖可并行 | 按需 1 次 |
| **XL** 疑难 | 竞态、数据迁移、核心算法 | 可直接请 Codex 审查，无需先让 DeepSeek 试错；规格清晰大块实现交 DeepSeek 并必检 | 按需 1 次 |

- **低风险**核对需求、文件差异和修改范围。**中风险**增加相关编译、测试与接口检查。**高风险**还需核对不变量、异常场景和回滚方案。
- 同一需求复用 `task_id`，并行模块用 `subtask_id`，重试递增 `attempt_id`。同一实现问题最多交给 DeepSeek 定向返工一次。账号、权限和环境错误先在本地排查。
- 分工由 [Antigravity 全局规则](multi-agent-dispatch/rules/multi-agent-dispatch.md) 和[分级细则](multi-agent-dispatch/rules/dispatch-tiers.md)指导。脚本负责检查授权目录、模型证据和调用锁。绕开脚本手动运行其他客户端时，这些约束不会自动生效。

<a id="install"></a>
## 安装教程

以下步骤面向 **Windows x64 + Windows PowerShell 5.1**。请在同一个 PowerShell 窗口依次执行，遇到红色错误先停止。教程以全新安装为例，已部署的机器请保留原文件，先核对差异。

### 1. 安装基础工具

| 准备项 | 用途与检查方法 |
| :-- | :-- |
| [Git for Windows](https://git-scm.com/download/win) | 克隆项目和应用补丁，运行 `git --version` |
| [Node.js](https://nodejs.org/en/download) | 建议使用 Node 24 x64，运行 `node --version` 和 `npm.cmd --version` |
| [Google Antigravity](https://antigravity.google/download) | 安装支持[插件](https://antigravity.google/docs/plugins/)的 Windows 客户端并登录 |
| [Codex CLI](https://developers.openai.com/codex/cli/) | 按官方 Windows 指南安装，确保能找到 `codex.exe`。执行 `codex login` 并选择 ChatGPT 登录 |
| [OpenCode v2.4.1](https://github.com/anomalyco/opencode/releases/tag/v2.4.1) | 下载 Windows x64 CLI 压缩包，第三步使用其中的 `opencode.exe` |
| [DeepSeek 开放平台](https://platform.deepseek.com/api_keys) | 创建自己的 API Key，确认账户可调用 [DeepSeek V4 Pro](https://api-docs.deepseek.com/) |

安装工具后重新打开 PowerShell。先检查 Codex 登录方式，确认使用的是预期的 ChatGPT 账号。

```powershell
git --version
node --version
npm.cmd --version
codex --version
codex login status
```

### 2. 克隆仓库并确定目录布局

V3.1 的脚本和插件含有绝对路径。使用原始布局时，三个目录应当平级。

```text
F:\Codex\Projects\
├── 多agent协作\                     本仓库
│   ├── multi-agent-dispatch\       Antigravity 插件快照
│   ├── 协作工具\                    调用、核验、统计
│   └── docs\setup\                 补丁和配置模板
├── OpenCode-DeepSeek\              OpenCode CLI、配置和本机凭据
└── OpenCode-Delegate-MCP\          Node 运行时与上游后端
```

```powershell
$ErrorActionPreference = 'Stop'
$base = 'F:\Codex\Projects'
$root = Join-Path $base '多agent协作'
$tools = Join-Path $root '协作工具'
$setup = Join-Path $root 'docs\setup'
$oc = Join-Path $base 'OpenCode-DeepSeek'
$bridge = Join-Path $base 'OpenCode-Delegate-MCP'
$up = Join-Path $bridge 'repo'
$plugin = Join-Path $env:USERPROFILE '.gemini\config\plugins\multi-agent-dispatch'

New-Item -ItemType Directory -Path $base -Force | Out-Null
if (-not (Test-Path -LiteralPath $root)) {
    git clone https://github.com/moonredd/multi-agent-dispatch.git $root
    if ($LASTEXITCODE) { throw 'Clone failed' }
}
Set-Location -LiteralPath $root
git remote get-url origin
```

<details>
<summary><b>没有 F 盘或使用其他安装目录？</b></summary>

先修改上面的 `$base`，克隆后在仓库根目录用 `git grep -n -F 'F:' -- 协作工具 multi-agent-dispatch` 查找安装路径。同步调整以下位置，再部署插件。

- `协作工具/deepseek-mcp/{launch,server,validator}.mjs` 中的运行时、凭据脚本、工具目录和后端路径。
- 两个 PowerShell 启动器中的安装路径和禁止目录、`allowed-roots.example.json` 的本地副本。
- 插件的 `mcp_config.json`、`rules/` 和 `skills/`。JSON 里的反斜杠需写成 `\\`。
- 若使用可选余额组件，也要检查 `DeepSeek余额/Balance.cs` 中的凭据位置。

只改 `allowed-roots.json` 可以增加**业务项目**所在的盘符，不能迁移**工具本身**。改完先做离线检查。

</details>

### 3. 配置 OpenCode 和 DeepSeek

将下载的 CLI 解压，将其中的 **`opencode.exe`** 放在 `$oc\bin\opencode.exe`。以下命令创建目录，并只在目标文件不存在时复制[配置示例](docs/setup/opencode.example.json)和[环境加载脚本](docs/setup/Set-OpenCodeEnvironment.ps1)。

```powershell
foreach ($sub in 'bin','config\opencode','data\opencode','cache','state','tmp','secrets') {
    New-Item -ItemType Directory -Path (Join-Path $oc $sub) -Force | Out-Null
}
$config = Join-Path $oc 'config\opencode\opencode.json'
$loader = Join-Path $oc 'Set-OpenCodeEnvironment.ps1'
if (-not (Test-Path -LiteralPath $config)) {
    Copy-Item -LiteralPath "$setup\opencode.example.json" -Destination $config
}
if (-not (Test-Path -LiteralPath $loader)) {
    Copy-Item -LiteralPath "$setup\Set-OpenCodeEnvironment.ps1" -Destination $loader
}
$exe = Join-Path $oc 'bin\opencode.exe'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "请先放入 $exe" }
```

用运行 Antigravity 的 Windows 账号完成一次密钥配置。密钥仅在本机输入框中粘贴，**不要写进提示词、命令正文或 Git**。

```powershell
$keyFile = Join-Path $oc 'secrets\deepseek-key.dpapi'
if (-not (Test-Path -LiteralPath $keyFile)) {
    $key = Read-Host 'DeepSeek API Key' -AsSecureString
    try {
        if ($key.Length -eq 0) { throw 'Empty key' }
        ConvertFrom-SecureString $key | Set-Content -LiteralPath $keyFile -Encoding ASCII
    } finally { $key.Dispose() }
}
```

在独立进程里检查模型列表。只查询目录，不发送生成任务。首次运行可能需要联网。预期输出包含 `deepseek/deepseek-v4-pro`。

```powershell
powershell.exe -NoProfile -Command ". '$loader' -WithKey; & '$exe' models --standalone" |
    Select-String -SimpleMatch 'deepseek/deepseek-v4-pro'
```

模型在列表中仅说明本机能识别这个 ID。真实执行后还要检查会话证据。已有 OpenCode 配置请同时核对 `title`、`summary`、`compaction` 等辅助任务使用的模型。示例将这些角色也设为 Pro。

### 4. 构建 MCP 后端

本项目直接导入 [opencode-delegate-mcp](https://github.com/mryesiller/opencode-delegate-mcp/tree/52440fd2277858bf1c066daa4bdee02ea596f92e) 的 `dist/backend.js`。下列步骤固定上游提交并应用 [Windows 适配补丁](docs/setup/opencode-standalone.patch)，让后端使用 `--standalone`、拒绝自动审批并取最后一条回复。补丁基于[上游 MIT 授权](docs/setup/opencode-delegate-mcp.LICENSE.txt)。

> 已有 `OpenCode-Delegate-MCP\repo` 时，不要直接切换其分支或重复打补丁。先核对现有版本和本地修改。下面的命令仅用于新目录。

```powershell
if (Test-Path -LiteralPath $up) { throw "已存在后端，请先核对 $up" }
New-Item -ItemType Directory -Path "$bridge\runtime" -Force | Out-Null
if (-not (Test-Path -LiteralPath "$bridge\runtime\node.exe")) {
    Copy-Item -LiteralPath (Get-Command node.exe).Source -Destination "$bridge\runtime\node.exe"
}
git clone https://github.com/mryesiller/opencode-delegate-mcp.git $up
if ($LASTEXITCODE) { throw 'Backend clone failed' }
git -C $up switch --detach 52440fd2277858bf1c066daa4bdee02ea596f92e
if ($LASTEXITCODE) { throw 'Backend checkout failed' }
git -C $up apply --check "$setup\opencode-standalone.patch"
if ($LASTEXITCODE) { throw 'Patch check failed' }
git -C $up apply "$setup\opencode-standalone.patch"
if ($LASTEXITCODE) { throw 'Patch failed' }
Push-Location -LiteralPath $up
try {
    npm.cmd ci --include=dev
    if ($LASTEXITCODE) { throw 'npm ci failed' }
    npm.cmd run build
    if ($LASTEXITCODE) { throw 'Backend build failed' }
} finally { Pop-Location }
Test-Path -LiteralPath "$up\dist\backend.js"
```

最后一行应为 `True`。保留 `repo\node_modules`，包装层还会从这里导入 MCP SDK 和 Zod。

### 5. 授权业务目录并安装插件

在配置里写**允许的项目父目录**，派工时传**具体项目子目录**。例如授权 `F:\Codex\Projects` 后，可对 `F:\Codex\Projects\dispatch-demo` 派工，不能把整个集合目录当项目。只加入你信任的父目录。

```powershell
$policy = Join-Path $tools 'allowed-roots.json'
if (-not (Test-Path -LiteralPath $policy)) {
    Copy-Item -LiteralPath "$tools\allowed-roots.example.json" -Destination $policy
}
(Get-Content -LiteralPath $policy -Raw -Encoding UTF8 | ConvertFrom-Json).allowed_roots
if (Test-Path -LiteralPath $plugin) { throw "插件已安装，请先备份并比较 $plugin" }
New-Item -ItemType Directory -Path (Split-Path $plugin -Parent) -Force | Out-Null
Copy-Item -LiteralPath "$root\multi-agent-dispatch" -Destination $plugin -Recurse
(Get-Content -LiteralPath "$plugin\plugin.json" -Raw -Encoding UTF8 | ConvertFrom-Json).version
```

预期版本为 `3.1.0`。打开 Antigravity 的插件设置，确认 `multi-agent-dispatch` 已启用。若已有旧版 `opencode_delegate` 注册，先备份并只停用重复项。重新打开工作区或新建对话，核对工具列表。

| 服务 | 应出现的工具 |
| --- | --- |
| `multi-agent-dispatch_opencode_delegate` | `get_delegate_config`、`list_models`、`delegate_task` |

用 `get_delegate_config` 核对 `locked_model` 和 `allowed_roots_enforced=true`。用 `list_models` 可直接传 `provider="deepseek"` 或 `contains="deepseek-v4-pro"`（包装层在本地过滤，不向本版 CLI 传位置参数）。

<a id="check"></a>
## 离线自检

先在空白示例项目中验证两个入口。下面的 `-DryRun` 不启动模型，也不占用一次调用锁。已有环境可以在新窗口直接运行本节。

```powershell
$base = 'F:\Codex\Projects'
$root = Join-Path $base '多agent协作'
$tools = Join-Path $root '协作工具'
$demo = Join-Path $base 'dispatch-demo'
if (-not (Test-Path -LiteralPath $demo)) {
    git init -b main $demo
    if ($LASTEXITCODE) { throw 'Demo setup failed' }
}
$reviewId = 'review-' + [guid]::NewGuid().ToString('N')
$workerId = 'worker-' + [guid]::NewGuid().ToString('N')
powershell.exe -NoProfile -File "$tools\Invoke-Codex.ps1" -Mode Review `
    -Directory $demo -TaskId $reviewId -Task 'Review only' -DryRun
powershell.exe -NoProfile -File "$tools\OpenCode-Pro.ps1" `
    -WorkingDirectory $demo -TaskId $workerId -Task 'Read only' -DryRun
```

两个结果均应为 `ok=true`、`dry_run=true`，并指向同一个 `dispatch-demo` 目录。Codex 应为 `read-only`，DeepSeek 的 `requested_model` 应为 `deepseek/deepseek-v4-pro`。此步骤只检查启动参数，不能确认登录、余额或真实模型身份。

<details>
<summary><b>维护者自检 · 运行模拟后端和 PowerShell 离线套件</b></summary>

先完成后端构建和插件部署。PowerShell 套件会创建临时目录、目录联接及模拟子进程，部分测试还依赖本机路径和回环网络。请在普通 Windows 会话中运行，检查报错内容，不要仅凭命令退出判断联接有效。

```powershell
& "$base\OpenCode-Delegate-MCP\runtime\node.exe" "$tools\deepseek-mcp\test-validator.mjs"
powershell.exe -NoProfile -File "$tools\test-offline-suite.ps1"
```

</details>

<a id="usage"></a>
## 开始使用

### 在 Antigravity 里派工

先打开一个具体项目，再在新对话中描述需求。以下三个示例独立使用。**真实外派会消耗 DeepSeek API 余额或 Codex 套餐额度。** 开始前确认目标目录，备份重要文件和未提交的修改。

**S 级 · 本地完成**

> 只由你修改 README 中的拼写错误，保留原有排版。核对 diff 后列出实际修改，不调用 DeepSeek 或 Codex。

**M 级 · DeepSeek 写代码，Antigravity 验收**

> 在空白的 dispatch-demo 项目里，用一次 DeepSeek V4 Pro 派工编写 sum.js 和 sum.test.js，导出 sum(values)，覆盖空数组、负数和小数。只允许修改这两个文件。DeepSeek 不执行命令，你核实模型和目录后在本地运行 node --test sum.test.js。报告测试结果和实际用量，不调用 Codex。

**XL 级 · Codex 独立二审**

> 检查当前项目中订单重复扣款的并发风险。先整理请求链路、不变量和复现条件，再让 Codex 以 Diagnose 模式做一次只读审查。请给出证据、涉及文件和最小修复建议。信息不足时明确说明，不直接修改代码。

### 看懂 DeepSeek 返回值

| 返回状态 | 下一步 |
| --- | --- |
| `ok=true` 且 `verification_status=verified` | 确认 `actual_model` 与 `session_directory`，再核对真实 diff、运行测试 |
| `unverified` 或 `actual_model=unknown` | 保留现场，检查会话导出。禁止自动整合和重跑 |
| `failed`、`model_mismatch` 或 `directory_mismatch` | 停止整合，核对实际写入范围与备份，排查配置 |
| `timeout` | 先查 `git status` 和文件变化。任务可能已写入部分内容 |

`verified` 表示本地会话导出的模型标识和工作目录通过核对。代码是否正确由 Antigravity 单独验收。

<details>
<summary><b>高级用法 · MCP 参数与独立命令行入口</b></summary>

### MCP 请求

在 `multi-agent-dispatch_opencode_delegate` 的 `delegate_task` 中传入以下参数。示例 ID 只代表一个独立需求。不要用重复提交或更换 ID 的方式绕过调用限制。

```json
{
  "directory": "F:\\Codex\\Projects\\dispatch-demo",
  "task": "仅新建 sum.js，使用 CommonJS 导出 sum(values)，空数组返回 0。不要执行 Shell。返回变更清单。",
  "task_id": "demo-sum-001",
  "attempt_id": 1,
  "model": "deepseek/deepseek-v4-pro",
  "auto_approve": false,
  "response_format": "json"
}
```

`task_id` 最长 64 字符，`subtask_id` 最长 32 字符，均只使用英文字母、数字、点、下划线和短横线。`attempt_id` 为 1～99 的整数。附件 `files` 必须位于真实目标目录内。不要传 `profile`、`session` 或 `continue_session`。

### 独立运行

下列命令复用离线自检中的变量。只选需要的一条执行，不要对同一任务同时走 MCP 和备用 CLI。

```powershell
# DeepSeek 备用入口。使用空白测试目录，先检查其中没有同名文件。
powershell.exe -NoProfile -File "$tools\OpenCode-Pro.ps1" `
    -WorkingDirectory $demo -TaskId $workerId `
    -Task '仅新建 add.js，使用 CommonJS 导出 add(a,b)。不要运行命令。'
```

```powershell
# Codex 只读审查。只提供自包含片段，不需要它搜索仓库。
powershell.exe -NoProfile -File "$tools\Invoke-Codex.ps1" `
    -Mode Review -Directory $demo -TaskId $reviewId `
    -TriggerReason independent-review `
    -Task '目标为求和。第 1 行 function add(a,b){return a-b}。指出错误和最小修复。'
```

| Codex 模式 | 适用情形 | 约束 |
| --- | --- | --- |
| `Review` | 短代码、小 diff | 禁用 Shell，直接内联代码，或使用 UTF-8 的 `-TaskFile` |
| `Diagnose` | 跨文件根因分析 | 只读，提供绝对路径、完整报错和调用链 |
| `Implement` | 已授权的代码实现 | 仅限物理路径不相交的副本，传 `-Directory`、`-OriginalDirectory` 和 `-ConfirmIsolatedCopy` |

如果脚本默认模型对你的账号不可用，先核对 `codex` 中可选择的模型，再用 `-Model` 显式指定。请在真实调用前确认，`-DryRun` 不会验证账号的模型权限。

</details>

<a id="metrics"></a>
## 验收与用量统计

Antigravity 按规则记录验收。手动运行时，先确认任务 ID 与实际执行记录一致。首次验收和最终交付是两个事件。同一任务已由总工程师记账时无需重复写入。

```powershell
powershell.exe -NoProfile -File "$tools\Show-Metrics.ps1" -AsJson
```

| 指标 | 应该怎样看 |
| --- | --- |
| `pending_tasks` | 尚无明确终态。执行进程返回成功不等于交付 |
| `deepseek_first_pass.acceptance_rate` | 关注首次验收结果，返工后通过不算首次通过 |
| `codex_subscription_reference` | 未缓存输入 + 0.1 × 缓存输入 + 4 × 输出，仅作比较，不代表官方扣费 |
| `end_to_end_delivery_duration_s` | 结合任务等级、返工与验收结果判断效率 |

<details>
<summary><b>手动记录一次验收</b></summary>

以下示例只适用于前面通过备用 CLI 运行的 `$workerId`，且该次任务已核对目录、模型、代码差异和测试，首次验收及最终验收均已通过。

```powershell
powershell.exe -NoProfile -File "$tools\Record-TaskOutcome.ps1" `
    -TaskId $workerId -ProjectDirectory $demo -RecordType first-pass-check `
    -FirstPassStatus passed -Outcome accepted -TaskTier M -RiskLevel medium
powershell.exe -NoProfile -File "$tools\Record-TaskOutcome.ps1" `
    -TaskId $workerId -ProjectDirectory $demo -RecordType outcome-update `
    -Outcome accepted -ReasonCode verified_ok -TaskTier M -RiskLevel medium
```

首次未通过用 `-FirstPassStatus failed -Outcome rejected`。最终结果按实际写入 `accepted`、`rejected` 或 `aborted`。账本位于 `协作工具\metrics\ledger.jsonl`。缺失费用或 token 用量应按未知处理，不能当作免费。

</details>

<a id="faq"></a>
## 常见问题

| 现象 | 检查方式 |
| --- | --- |
| 找不到 `codex.exe` | 重新打开终端，确认 `codex --version` 可用。若只有命令包装器，将当前进程的 `CODEX_EXE` 指向实际的 `codex.exe` |
| 拒绝目标目录 | 核对 `allowed-roots.json` 和真实物理路径，传具体业务项目，避免盘符根目录、项目集合、配置目录或工具目录 |
| 插件没有工具或出现两份 | 确认插件目录没有多嵌套一层，检查 Node 路径、`dist/backend.js`、重复注册项，重启新对话 |
| `models` 查询提示服务端口占用 | 先用第三步的 `models --standalone` 诊断。MCP 的列表查询仍依赖上游服务状态 |
| 密钥解密失败 | 确认加载脚本和密钥文件存在。更换用户或电脑时使用新环境重新录入，勿复制他人的密钥文件 |
| 中文路径下找不到文件 | 在任务中写完整绝对路径。短代码审查可以直接内联 |
| `codex_quota_limit_reached` | 检查该需求的历史尝试。仅在用户明确同意追加调用后使用 `-AllowAdditionalCall` 和 `-UserApprovalNote` |
| 需要暂停协作 | 在 Antigravity 停用此插件，重开对话。更新前先备份已安装的插件，仓库快照不会自动同步 |

> [!CAUTION]
> 启用外派前检查项目是否允许把相关代码交给所选模型。目录校验不能替代代码脱敏与权限审查。勿提交 `secrets`、本地授权配置、运行日志、备份或用量账本。开启 `-SaveRawLogs` 后原始日志可能包含任务正文。

## 继续阅读

[插件入口](multi-agent-dispatch/plugin.json) · [调度规则](multi-agent-dispatch/rules/multi-agent-dispatch.md) · [DeepSeek 技能](multi-agent-dispatch/skills/opencode-deepseek/SKILL.md) · [工具与交接说明](协作工具/README.md) · [可选余额小组件源码](DeepSeek余额/Balance.cs)

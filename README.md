# Multi-Agent Dispatch · V3.1

Windows 本地三方协作工具。Antigravity 负责规划和验收，DeepSeek V4 Pro 承接常规开发，Codex 按需诊断或独立审查。目标是在保持交付质量的同时减少 Codex 套餐用量。

## 如何分工

```mermaid
flowchart TD
    U[用户需求] --> A[Antigravity · 规划与任务分级]
    A --> L[本地工具 · 检索、精确修改与测试]
    A --> D[DeepSeek V4 Pro · 成块开发]
    A -. 疑难或高风险 .-> C[Codex · 诊断与独立审查]
    L --> Q[Antigravity · 按风险验收]
    D --> Q
    C --> Q
    Q -->|通过| R[整合交付与用量记录]
    Q -->|未通过| F[定位失败原因]
    F -. 必要时定向返工 .-> A
```

任务预算分 S、M、L、XL 四档，验收深度分低、中、高三档。即使只改一行，涉及权限或数据安全时也需要高风险验收。Codex 每项需求默认最多一次，追加调用需要用户明确同意。

## 目录

| 位置 | 内容 |
| --- | --- |
| [协作工具](协作工具/README.md) | Codex 三模式入口、DeepSeek Pro 备用入口、MCP 包装层、统计与离线测试 |
| [Antigravity 插件](multi-agent-dispatch/) | V3.1 插件快照，含全局调度规则、分级细则、技能及 MCP 注册配置 |
| [分级细则](multi-agent-dispatch/rules/dispatch-tiers.md) | 任务软预算与分级验收要求 |
| [V3.0 实施提示词](docs/Antigravity三方协作提示词_V3.0_最终版.txt) | 历史实施方案，V3.1 调度以插件规则为准 |
| [余额小组件](DeepSeek余额/Balance.cs) | 可选 Windows 桌面余额显示工具的 C# 源码 |

## 在另一台 Windows 电脑恢复

1. 当前脚本按 `F:\Codex\Projects\多agent协作` 布局编写。使用其他目录时，先核对脚本、MCP 注册文件和插件规则中的绝对路径。
2. 准备 Windows PowerShell、Git、Codex CLI 与 ChatGPT 登录。另行准备同级的 `OpenCode-Delegate-MCP` 和 `OpenCode-DeepSeek`，包括 Node 运行时、已构建的后端、依赖、OpenCode CLI 和本机凭据加载脚本。这些外部依赖和密钥未随仓库发布。
3. 首次部署时将 `协作工具/allowed-roots.example.json` 复制为同目录的 `allowed-roots.json`，仅授权可信的项目父目录。保留已有机器的本地配置。
4. 核对插件路径，备份已有插件，再将 `multi-agent-dispatch` 部署到 `%USERPROFILE%\.gemini\config\plugins\`。避免同一 MCP 服务重复注册。仓库中的插件快照与已安装目录独立。
5. 参阅[使用说明](协作工具/README.md)，先用 `-DryRun` 检查参数，再决定是否进行真实模型联调。离线测试使用模拟执行器，部分用例依赖本机目录、插件和 Windows 目录联接权限。

## 数据与费用

实际授权目录、运行日志、用量账本、验收产物、备份、可执行文件和凭据保留在本地。Codex 加权用量仅用于趋势比较。调用真实模型会消耗套餐额度或 API 余额。

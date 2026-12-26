# 🐙 Claude Octopus

<p align="center">
  <strong>不要只信任单一模型，用多模型共识交付代码。</strong><br/>
  <a href="../README.md">English</a> · 简体中文 · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a>
</p>

每个 AI 模型都有盲区。Claude Octopus 在内置 Claude Code 宿主之外，支持 12 个外部模型提供方集成（Codex、Antigravity CLI、Copilot、Qwen、Ollama、Perplexity、OpenRouter、OrcaRouter、OpenCode、Cursor CLI、Grok 与 Kimi Code），并通过 **75% 共识闸门**在代码上线前暴露模型间的分歧。

**日常优先 Claude 原生能力，复杂场景升级到 Octopus。** 常规单模型任务继续使用 Claude 原生 `/init`、`/review` 与 `/security-review`；当你需要 3 个以上模型家族（Claude + Codex + Antigravity + 8+ 提供方）交叉验证、对抗式 PR 审查或结构化多模型工程交付时，显式调用 `/octo:*`。

> 独立开源项目（`@nyldn/octopus`），与 Anthropic 无隶属、背书或赞助关系。
> 🆕 详细版本演进请见 **[What's New](../docs/WHATS-NEW.md)** 与完整 **[CHANGELOG](../CHANGELOG.md)**。

![OctoBench 多模型共识基准测试](../assets/octobench-hero.svg)

*自报、未验证的 24 任务盲测 A/B 实时基准（由 Opus 综合 `claude-sonnet-5-5` + `gpt-6.2-sol` + `gemini-4-neon`，`gpt-6.3-astra` + `claude-opus-5-5` 双裁判评分：88.1% 对比 81.1%，+7.0 个百分点；同时包含离线 `--stub` 测试基线）。详见 **[docs/BENCHMARKS.md](../docs/BENCHMARKS.md)**。*

---

## 快速开始

通过 Claude Code 插件市场安装，或从 GitHub 安装 `octopus` 命令以配置多个宿主。方式二会列出在各宿主中启用 Octopus 的命令，请一并执行。再次运行方式二的命令即可更新。

```bash
# 方式一 — Claude Code 插件市场（或在会话中执行 /plugin install octo@nyldn-plugins）
claude plugin marketplace add https://github.com/nyldn/plugins.git && claude plugin install octo@nyldn-plugins

# 方式二 — 跨宿主 CLI 与安装器，从 GitHub 获取最新版本标签（需要 Node 20+ 与 Git）
npm install -g "github:nyldn/claude-octopus#semver:*" && octopus install --host auto --apply && octopus setup
# Preview first without installing: npx "github:nyldn/claude-octopus#semver:*" install --dry-run
```

起步**无需**任何外部提供方 —— Claude 已内置；检测到其他 CLI 或 API 密钥后会自动启用。

- **默认静默：** 所有命令与技能均需显式触发（`/octo:*`），普通对话不会自动调用付费外部模型。
- **原生 Windows（Node 20+）与 POSIX：** 原生支持 Linux、macOS 与 Windows（`bin/octopus.cmd` 与 Node 20+ 安全护栏），可随时运行 `octopus doctor` 与 `octopus repair --dry-run` 检查安装健康状态。
- **零 Hook 精简起步清单：** 安全敏感团队或无 Hook 宿主可使用 [`config/starter-hook-free-manifest.json`](../config/starter-hook-free-manifest.json)（10 个核心命令、`"hooks": {}`），或执行 `octopus install --hook-free --apply`（预览：`npx "github:nyldn/claude-octopus#semver:*" install --hook-free --dry-run`）。

---

## 三大旗舰工作流

1. **`/octo:review` 与开箱即用的 GitHub PR 共识闸门** — 在合并前由 Claude、Codex 与 Antigravity 联合交叉审查变更，同时支持接入 GitHub Actions PR 门禁，详见 **[PR 共识闸门指南](../docs/PR-GATE.md)**。
2. **`/octo:council` 多模型专家委员会** — 组建 3/5/7 席位跨模型家族审议团（支持 `advice`、`decision`、`plan`、`implement`、`review` 目标模式），内置法定人数、关键一票否决与预算上限控制。
3. **`/octo:embrace` 与 `octopus map`** — 按双钻流程（Discover → Define → Develop → Deliver）推进交付并在阶段间执行 75% 共识闸门；配合 `octopus map` 生成紧凑的代码库结构图，让所有参与模型共享统一上下文。

---

## 10 个最核心命令

完整命令与技能说明请查看 **[完整命令参考](../docs/COMMAND-REFERENCE.md)**。先从这 10 个核心命令上手：

| 命令 | 用途 |
|------|------|
| `/octo:setup` | 检测已安装的提供方与认证状态，配置路由与成本模式 |
| `/octo:embrace <task>` | 完整四阶段工作流（探索 → 定义 → 开发 → 交付）与共识闸门 |
| `/octo:review [target]` | 多模型对抗式代码与 PR 审查并聚合缺陷清单 |
| `/octo:council <topic>` | 带法定人数、否决权与预算门限的多模型专家审议 |
| `/octo:debate <a vs b>` | 结构化跨模型辩论并输出 75% 共识结论 |
| `/octo:research <query>` | 带来源归因的多模型并行调研（支持轻/标准/深度模式） |
| `/octo:security` | 多模型 OWASP 安全漏洞审计与修复建议 |
| `/octo:debug <issue>` | 根因定位与可选的跨模型第二意见升级 |
| `/octo:tdd <feature>` | 测试驱动开发（红-绿-重构）与验证门禁 |
| `/octo:auto <goal>` | 自然语言意图路由器，自动匹配合适工作流 |

---

## 开放生态与更多文档

Octopus 对齐 **Agent Plugins v1.0.0** 开放 `plugin.json` 标准，并为 Codex、Cursor、Factory AI Droid、GitHub Copilot CLI、OpenCode 与 `skills.sh` 提供零 Hook 适配包。

- **[英文完整版 README](../README.md)** — 完整参数、版本信息与架构细节
- **[OctoBench 基准测试](../docs/BENCHMARKS.md)** · **[GitHub PR 共识闸门](../docs/PR-GATE.md)**
- **[命令参考](../docs/COMMAND-REFERENCE.md)** · **[架构文档](../docs/ARCHITECTURE.md)** · **[市场提交与规范](../docs/MARKETPLACE-SUBMISSIONS.md)**
- **[安装健康检查](../docs/INSTALLATION-HEALTH.md)** · **[故障排查](../docs/TROUBLESHOOTING.md)** · **[更新摘要](../docs/WHATS-NEW.md)** · **[MIT 许可证](../LICENSE)**

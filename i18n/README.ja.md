# 🐙 Claude Octopus

<p align="center">
  <strong>単一モデルだけに頼らない。マルチモデル合意で安全にリリースする。</strong><br/>
  <a href="../README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · 日本語 · <a href="README.ko.md">한국어</a>
</p>

すべての AI モデルには死角があります。Claude Octopus は組み込みの Claude Code ホストに加え、12 の外部プロバイダー統合（Codex、Antigravity CLI、Copilot、Qwen、Ollama、Perplexity、OpenRouter、OrcaRouter、OpenCode、Cursor CLI、Grok、Kimi Code）を連携させ、**75% コンセンサスゲート**で出荷前にモデル間の見解の相違を検出します。

**通常作業は Claude ネイティブ優先、重要な判断は Octopus へエスカレーション。** 日常の単一モデル作業には Claude 標準の `/init`、`/review`、`/security-review` を使い、3 つ以上のモデルファミリー（Claude + Codex + Antigravity + 8 以上のプロバイダー）による合意形成・敵対的 PR レビュー・構造化開発が必要なときに `/octo:*` を明示的に起動します。

> 独立したオープンソースプロジェクト（`@nyldn/octopus`）であり、Anthropic 社との提携・承認・スポンサー関係はありません。
> 🆕 詳細なリリース履歴は **[What's New](../docs/WHATS-NEW.md)** または **[CHANGELOG](../CHANGELOG.md)** をご覧ください。

![OctoBench マルチモデル合意ベンチマーク](../assets/octobench-hero.svg)

*自己申告・未検証のライブ 24 タスク盲検 A/B ベンチマーク（`claude-sonnet-5-5` + `gpt-6.2-sol` + `gemini-4-neon` を Opus で統合、`gpt-6.3-astra` + `claude-opus-5-5` によるデュアルジャッジ採点: 88.1% 対 81.1%、+7.0 ポイント；オフライン `--stub` ハーネスも同梱）。詳細は **[docs/BENCHMARKS.md](../docs/BENCHMARKS.md)** を参照してください。*

---

## クイックスタート

Claude Code プラグインマーケットプレイスから導入するか、GitHub から `octopus` コマンドをインストールして複数のホストを設定できます。方法 2 では、各ホストで Octopus を有効にするコマンドが表示されるので、それも実行してください。方法 2 のコマンドを再実行すると更新されます。

```bash
# 方法 1 — Claude Code プラグインマーケットプレイス（セッション内: /plugin install octo@nyldn-plugins）
claude plugin marketplace add https://github.com/nyldn/plugins.git && claude plugin install octo@nyldn-plugins

# 方法 2 — クロスホスト対応 CLI ＆インストーラー、GitHub の最新バージョンタグ（Node 20+ と Git が必要）
npm install -g "github:nyldn/claude-octopus#semver:*" && octopus install --host auto --apply && octopus setup
# Preview first without installing: npx "github:nyldn/claude-octopus#semver:*" install --dry-run
```

開始時に外部プロバイダーは**不要**です。Claude は組み込まれており、追加の CLI や API キーは検出され次第自動的に有効化されます。

- **デフォルト休止（Dormant by default）:** すべてのコマンドとスキルは明示実行（`/octo:*`）のみで動作し、通常のプロンプトで外部プロバイダーを自動呼び出ししません。
- **ネイティブ Windows（Node 20+）＆ POSIX 対応:** Linux、macOS、ネイティブ Windows（`bin/octopus.cmd` と Node 20+ 安全ガード）をサポート。`octopus doctor` や `octopus repair --dry-run` で状態を確認できます。
- **フックなし軽量スターター:** シェルフックを禁止するチームやフック非対応ホスト向けに [`config/starter-hook-free-manifest.json`](../config/starter-hook-free-manifest.json)（10 コアコマンド、`"hooks": {}`）と `octopus install --hook-free --apply`（プレビュー: `npx "github:nyldn/claude-octopus#semver:*" install --hook-free --dry-run`）を用意しています。

---

## 3 つの主力ワークフロー

1. **`/octo:review` ＆ GitHub PR コンセンサスゲート** — マージ前に Claude・Codex・Antigravity で差分をクロスチェック。GitHub Actions にそのまま組み込めるマルチモデル PR ゲートは **[PR ゲートガイド](../docs/PR-GATE.md)** を参照してください。
2. **`/octo:council` — マルチ LLM ペルソナ評議会** — 3/5/7 席の異種モデルパネルで構造化討議（`advice` / `decision` / `plan` / `implement` / `review`）。定足数、重要拒否権（critical-veto）、予算上限ゲートを備えます。
3. **`/octo:embrace` ＆ `octopus map`** — ダブルダイヤモンド工程（Discover → Define → Develop → Deliver）を 75% 合意ゲート付きで実行。`octopus map` が生成する構造化コードベースマップにより全モデルが正確な前提を共有します。

---

## まず押さえる 10 のコアコマンド

全コマンド・スキルの詳細は **[コマンドリファレンス](../docs/COMMAND-REFERENCE.md)** を参照してください。

| コマンド | 用途 |
|----------|------|
| `/octo:setup` | 利用可能なプロバイダーと認証状態を検出しルーティングを設定 |
| `/octo:embrace <task>` | 4 フェーズ（探索→定義→開発→納品）の合意ゲート付き一気通貫実行 |
| `/octo:review [target]` | 複数モデルによる敵対的コード／PR レビューと指摘統合 |
| `/octo:council <topic>` | 定足数・拒否権・予算制御を備えたマルチモデル評議会 |
| `/octo:debate <a vs b>` | 複数プロバイダーによる構造化ディベートと 75% 合意統合 |
| `/octo:research <query>` | 出典・モデル帰属付きマルチプロバイダー調査（breadth 調整可） |
| `/octo:security` | OWASP 観点のマルチモデル脆弱性監査と修正提案 |
| `/octo:debug <issue>` | 根本原因の特定と必要に応じたセカンドオピニオン照会 |
| `/octo:tdd <feature>` | テスト駆動開発（Red-Green-Refactor）と検証ゲート |
| `/octo:auto <goal>` | 自然言語の意図から最適なワークフローを選択するルーター |

---

## オープンエコシステムと関連ドキュメント

Octopus は **Agent Plugins v1.0.0** オープン `plugin.json` 標準に準拠し、Codex、Cursor、Factory AI Droid、GitHub Copilot CLI、OpenCode、`skills.sh` 向けにフックなしアダプターを提供します。

- **[英語版 README（完全版）](../README.md)** — 詳細仕様・コスト試算・環境変数リファレンス
- **[OctoBench ベンチマーク](../docs/BENCHMARKS.md)** · **[GitHub PR コンセンサスゲート](../docs/PR-GATE.md)**
- **[コマンドリファレンス](../docs/COMMAND-REFERENCE.md)** · **[アーキテクチャ](../docs/ARCHITECTURE.md)** · **[マーケットプレイス申請ガイド](../docs/MARKETPLACE-SUBMISSIONS.md)**
- **[インストール診断](../docs/INSTALLATION-HEALTH.md)** · **[トラブルシューティング](../docs/TROUBLESHOOTING.md)** · **[更新履歴サマリー](../docs/WHATS-NEW.md)** · **[MIT ライセンス](../LICENSE)**

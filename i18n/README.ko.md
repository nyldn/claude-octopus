# 🐙 Claude Octopus

<p align="center">
  <strong>단일 모델만 믿지 마세요. 멀티모델 합의로 안전하게 배포하세요.</strong><br/>
  <a href="../README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.ja.md">日本語</a> · 한국어
</p>

모든 AI 모델에는 사각지대가 있습니다. Claude Octopus는 내장 Claude Code 호스트와 함께 12개의 외부 프로바이더 통합(Codex, Antigravity CLI, Copilot, Qwen, Ollama, Perplexity, OpenRouter, OrcaRouter, OpenCode, Cursor CLI, Grok, Kimi Code)을 조율하며, **75% 합의 게이트**로 배포 전 모델 간 의견 충돌을 잡아냅니다.

**평소엔 Claude 네이티브 우선, 중요한 결정은 Octopus로 에스컬레이션.** 일상적인 단일 모델 작업은 Claude 기본 `/init`, `/review`, `/security-review`를 사용하고, 3개 이상의 모델 패밀리(Claude + Codex + Antigravity + 8개 이상 프로바이더) 합의 검증, 적대적 PR 리뷰, 구조화된 멀티-LLM 개발이 필요할 때 `/octo:*`를 명시적으로 호출하세요.

> 독립 오픈소스 프로젝트(`@nyldn/octopus`)이며 Anthropic의 공식 제휴·승인·후원 프로젝트가 아닙니다.
> 🆕 상세 릴리스 내역은 **[What's New](../docs/WHATS-NEW.md)** 및 전체 **[CHANGELOG](../CHANGELOG.md)**를 참고하세요.

![OctoBench 멀티모델 합의 벤치마크](../assets/octobench-hero.svg)

*자가 보고·미검증 라이브 24개 작업 블라인드 A/B 벤치마크(`claude-sonnet-5-5` + `gpt-6.2-sol` + `gemini-4-neon`의 Opus 통합 결과, `gpt-6.3-astra` + `claude-opus-5-5` 듀얼 저지 채점: 88.1% 대 81.1%, +7.0 pts; 오프라인 `--stub` 하네스 포함). 자세한 내용은 **[docs/BENCHMARKS.md](../docs/BENCHMARKS.md)**에서 확인하세요.*

---

## 빠른 시작

Claude Code 플러그인 마켓플레이스로 설치하거나, GitHub에서 `octopus` 명령을 설치해 여러 호스트를 설정할 수 있습니다. 방법 2는 각 호스트에서 Octopus를 활성화하는 명령을 출력하므로 해당 명령도 실행하세요. 방법 2 명령을 다시 실행하면 업데이트됩니다.

```bash
# 방법 1 — Claude Code 플러그인 마켓플레이스 (세션 내부: /plugin install octo@nyldn-plugins)
claude plugin marketplace add https://github.com/nyldn/plugins.git && claude plugin install octo@nyldn-plugins

# 방법 2 — 크로스 호스트 CLI 및 인스톨러, GitHub 최신 안정 버전 (Node 20+ 및 Git 필요)
npm install -g "github:nyldn/claude-octopus#semver:*" && octopus install --host auto --apply && octopus setup
# Preview first without installing: npx "github:nyldn/claude-octopus#semver:*" install --dry-run
```

시작할 때 외부 프로바이더가 **전혀** 필요하지 않습니다. Claude가 기본 내장되어 있으며 추가 CLI나 API 키가 감지되면 자동으로 활성화됩니다.

- **기본 휴면(Dormant by default):** 모든 명령어와 스킬은 명시적 호출(`/octo:*`)로만 동작하며 일반 프롬프트에서 유료 외부 모델을 자동 호출하지 않습니다.
- **네이티브 Windows(Node 20+) 및 POSIX 지원:** Linux, macOS, 네이티브 Windows(`bin/octopus.cmd`, Node 20+ 안전 가드)를 모두 지원합니다. `octopus doctor`와 `octopus repair --dry-run`으로 설치 상태를 점검하세요.
- **훅 없는 경량 스타터:** 셸 훅이 제한된 보안 환경이나 훅 미지원 호스트는 [`config/starter-hook-free-manifest.json`](../config/starter-hook-free-manifest.json)(핵심 10개 명령어, `"hooks": {}`) 또는 `octopus install --hook-free --apply`(미리보기: `npx "github:nyldn/claude-octopus#semver:*" install --hook-free --dry-run`)를 사용할 수 있습니다.

---

## 3대 대표 워크플로우

1. **`/octo:review` & 턴키 GitHub PR 합의 게이트** — 머지 전 Claude·Codex·Antigravity가 변경 사항을 교차 검증합니다. GitHub Actions에 바로 적용할 수 있는 멀티모델 PR 게이트 설정은 **[PR 게이트 가이드](../docs/PR-GATE.md)**를 참고하세요.
2. **`/octo:council` — 멀티-LLM 페르소나 위원회** — 3/5/7석 규모의 다중 모델 패널로 구조화된 심의(`advice`, `decision`, `plan`, `implement`, `review`)를 진행하며 정족수, 치명적 거부권(critical-veto), 예산 상한 게이트를 지원합니다.
3. **`/octo:embrace` & `octopus map`** — 더블 다이아몬드 4단계(Discover → Define → Develop → Deliver)를 75% 합의 게이트와 함께 실행하며, `octopus map`이 생성하는 구조적 코드베이스 맵으로 모든 모델이 동일한 저장소 컨텍스트를 공유합니다.

---

## 핵심 명령어 10선

전체 명령어 및 스킬 안내는 **[전체 명령어 레퍼런스](../docs/COMMAND-REFERENCE.md)**를 확인하세요.

| 명령어 | 설명 |
|--------|------|
| `/octo:setup` | 설치된 프로바이더와 인증 상태를 감지하고 라우팅/비용 정책 설정 |
| `/octo:embrace <task>` | 합의 게이트가 포함된 전체 4단계(탐색→정의→개발→배포) 실행 |
| `/octo:review [target]` | 멀티모델 적대적 코드 및 PR 리뷰와 결함 통합 리포트 |
| `/octo:council <topic>` | 정족수·거부권·예산 한도를 갖춘 멀티모델 전문가 위원회 심의 |
| `/octo:debate <a vs b>` | 구조화된 프로바이더 간 토론 및 75% 합의 요약 |
| `/octo:research <query>` | 출처 및 모델 기여도가 표기되는 다중 프로바이더 리서치 |
| `/octo:security` | 멀티모델 OWASP 취약점 보안 감사 및 우선순위별 개선안 |
| `/octo:debug <issue>` | 근본 원인 분석 및 필요 시 교차 모델 세컨드 오피니언 |
| `/octo:tdd <feature>` | 검증 게이트가 포함된 테스트 주도 개발(Red-Green-Refactor) |
| `/octo:auto <goal>` | 자연어 의도를 분석해 적합한 워크플로우를 선택하는 라우터 |

---

## 오픈 생태계 및 문서

Octopus는 **Agent Plugins v1.0.0** 개방형 `plugin.json` 표준을 따르며 Codex, Cursor, Factory AI Droid, GitHub Copilot CLI, OpenCode, `skills.sh`용 제로 훅 어댑터를 제공합니다.

- **[영문 전체 README](../README.md)** — 상세 설정, 비용 모델, 비교표
- **[OctoBench 벤치마크](../docs/BENCHMARKS.md)** · **[GitHub PR 합의 게이트](../docs/PR-GATE.md)**
- **[명령어 레퍼런스](../docs/COMMAND-REFERENCE.md)** · **[아키텍처](../docs/ARCHITECTURE.md)** · **[마켓플레이스 등록 가이드](../docs/MARKETPLACE-SUBMISSIONS.md)**
- **[설치 상태 진단](../docs/INSTALLATION-HEALTH.md)** · **[문제 해결](../docs/TROUBLESHOOTING.md)** · **[업데이트 요약](../docs/WHATS-NEW.md)** · **[MIT 라이선스](../LICENSE)**

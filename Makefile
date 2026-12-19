.PHONY: test test-deps test-smoke test-unit test-unit-deep test-symlink-sensitive test-integration test-live test-root test-coverage test-all test-plugin-name validate-plugin-assembly clean-tests help sync sync-check ci-quick ci-changed ci-local

# Default local unit test concurrency to detected CPU cores capped at 4
# (explicit OCTO_TEST_JOBS=N overrides this).
OCTO_TEST_JOBS ?= $(shell n=$$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2); if [ "$$n" -gt 4 ]; then echo 4; elif [ "$$n" -lt 1 ]; then echo 1; else echo "$$n"; fi)

# Default: smoke + unit (fast feedback)
test: test-smoke test-unit

# Real model calls. Explicit target; never part of the default CI tiers.
.PHONY: test-native-evals
test-native-evals:
	claude plugin eval . --runs 1 --ablation none --model opus --concurrency 1 --max-cost-usd 3 --no-publish --trust-plugin

# Explicit bootstrap: ordinary tests remain offline after dependency setup.
test-deps:
	@command -v node >/dev/null 2>&1 || { echo "Contributor test suite requires Node.js >= 22.15.0 (>= 23.7.0 / >= 24) (node not found). Direct launcher npm run test:node requires Node.js >= 18.17.0." >&2; exit 2; }
	@NODE_OPTIONS= node -e 'const [M,m]=process.versions.node.split(".").map(p=>Number.parseInt(p,10)); if (!((M===22&&m>=15)||(M===23&&m>=7)||M>=24)) { console.error("Contributor test suite requires Node.js >= 22.15.0 (>= 23.7.0 / >= 24) for typed node:test case reporting (found " + process.versions.node + "). Direct launcher npm run test:node requires Node.js >= 18.17.0."); process.exit(2); }'
	@if [ -f mcp-server/package-lock.json ]; then \
		npm --prefix mcp-server ci --ignore-scripts --no-audit --no-fund; \
	else \
		npm --prefix mcp-server install --ignore-scripts --no-audit --no-fund --package-lock=false; \
	fi

# Regenerate ALL derived artifacts (run after changing commands/skills/agents or plugin.json)
# See RELEASING.md step 3 for the artifact-to-generator map.
sync:
	@./scripts/sync-readme.py
	@./scripts/sync-marketplace.sh
	@./scripts/build-factory-skills.sh
	@node scripts/generate-compatibility-table.mjs --require-markers --out docs/PLUGIN-COMPATIBILITY.md
	@test -f portable/OCTOPUS.md && rm -f adapters/gemini/OCTOPUS.md adapters/devin/AGENTS.md && cp portable/OCTOPUS.md adapters/gemini/OCTOPUS.md && cp portable/OCTOPUS.md adapters/devin/AGENTS.md

# Verify derived artifacts are current (what CI enforces)
sync-check:
	@./scripts/sync-readme.py --check
	@./scripts/sync-marketplace.sh --check
	@./scripts/build-factory-skills.sh --check
	@node scripts/generate-compatibility-table.mjs --require-markers --check docs/PLUGIN-COMPATIBILITY.md
	@test ! -L adapters/gemini/OCTOPUS.md && cmp -s portable/OCTOPUS.md adapters/gemini/OCTOPUS.md || { echo "CHECK: adapters/gemini/OCTOPUS.md is out of date; run make sync" >&2; exit 1; }
	@test ! -L adapters/devin/AGENTS.md && cmp -s portable/OCTOPUS.md adapters/devin/AGENTS.md || { echo "CHECK: adapters/devin/AGENTS.md is out of date; run make sync" >&2; exit 1; }

# Cheap offline feedback before push. Exact-head hosted gates own merge/release.
ci-quick: sync-check test-smoke

# Optional complete local diagnosis, or fallback when hosted CI is unavailable.
ci-local: sync-check test-smoke test-unit-deep test-integration
	@echo "ci-local complete: smoke, full unit, and integration gates passed"

# Changed-path coverage; shared or unknown changes fail closed to ci-local.
ci-changed:
	@./scripts/ci-changed.sh

# Validate plugin name (critical - prevents command prefix breakage)
test-plugin-name:
	@./tests/validate-plugin-name.sh

# Validate skills, commands, agents, connector metadata, and plugin manifests
validate-plugin-assembly:
	@./scripts/validate-plugin-assembly.py --root .

# Run all tests
test-all: test-smoke test-unit-deep test-integration

# Smoke tests (pre-commit, <30s)
test-smoke: test-plugin-name
	@echo "Running smoke tests..."
	@./tests/run-all.sh smoke

# Core hermetic unit suite used for fast feedback and the normal CI lane.
test-unit:
	@echo "Running core unit tests (jobs=$(OCTO_TEST_JOBS))..."
	@./tests/run-all.sh unit --jobs=$(OCTO_TEST_JOBS) --exclude=unit/test-council-command.sh

# Complete hermetic unit suite, including the slower council contract.
test-unit-deep:
	@echo "Running full unit tests (including deep council contract)..."
	@./tests/run-all.sh unit

# Pull-request symlink lane: avoid a third full unit pass while preserving every
# suite that explicitly exercises logical and physical path behavior.
test-symlink-sensitive:
	@echo "Running symlink-sensitive unit tests..."
	@./tests/run-all.sh symlink-sensitive

# Hermetic integration suite
test-integration:
	@echo "Running integration tests..."
	@./tests/run-all.sh integration

# Live tests - real Claude Code sessions (2-5min per test, uses API)
test-live:
	@echo "Running live tests (real Claude Code sessions)..."
	@echo "WARNING: This makes real API calls"
	@./tests/run-all.sh live

# tests/ root category (see #741 — not run by any CI gate)
test-root:
	@echo "Running tests/ root suites..."
	@./tests/run-all.sh root

# Coverage report
test-coverage:
	@echo "Generating coverage report..."
	@./tests/helpers/generate-coverage-report.sh

# Verbose mode for debugging
test-verbose:
	@VERBOSE=true ./tests/run-all.sh all

# Clean test artifacts
clean-tests:
	@echo "Cleaning test artifacts..."
	@rm -rf tests/tmp/
	@rm -f test-results*.xml
	@rm -f coverage*.xml
	@rm -f /tmp/test_*.log
	@echo "Test artifacts cleaned"

# Help
help:
	@echo "Claude Octopus Test Suite"
	@echo ""
	@echo "Usage:"
	@echo "  make test              - Run smoke + unit tests (default)"
	@echo "  make test-all          - Run smoke, unit, and integration tests"
	@echo "  make test-smoke        - Run smoke tests"
	@echo "  make test-unit         - Run the core unit suite (fast feedback)"
	@echo "  make test-unit-deep    - Run the complete unit suite, including council"
	@echo "  make test-integration  - Run hermetic integration tests"
	@echo "  make ci-quick          - Check generated artifacts and smoke before push"
	@echo "  make ci-changed        - Run fail-closed tests selected from changed files"
	@echo "  make ci-local          - Run optional complete local smoke, unit, and integration diagnosis"
	@echo "  make test-live         - Run live tests (real Claude sessions, real API cost)"
	@echo "  make test-root         - Run tests/ root suites (not in CI, see #741)"
	@echo "  make test-coverage     - Generate coverage report"
	@echo "  make validate-plugin-assembly - Validate plugin assembly structure"
	@echo "  make test-verbose      - Run all tests with verbose output"
	@echo "  make clean-tests       - Clean test artifacts"
	@echo "  make help              - Show this help message"
	@echo ""
	@echo "For more details, see tests/README.md"

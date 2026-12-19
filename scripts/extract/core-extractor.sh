#!/usr/bin/env bash
# Core extraction orchestrator for /octo:extract command
# Implements PRD v2.0 - Design System & Product Reverse-Engineering

set -euo pipefail

# Source common utilities
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

# shellcheck source=../lib/common.sh
source "${PLUGIN_ROOT}/scripts/lib/common.sh" 2>/dev/null || true

# Configuration
EXTRACTION_VERSION="1.0.0"
DEFAULT_OUTPUT_DIR="./octopus-extract"
CONSENSUS_THRESHOLD=0.67

# Color codes
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m' # No Color

# Logging functions
log_info() {
  echo -e "${BLUE}ℹ${NC} $*"
}

log_success() {
  echo -e "${GREEN}✓${NC} $*"
}

log_warning() {
  echo -e "${YELLOW}⚠${NC} $*"
}

log_error() {
  echo -e "${RED}✗${NC} $*" >&2
}

# Usage information
usage() {
  cat <<EOF
Usage: core-extractor.sh <directory> [options]

Local file-index mode: scan a local directory for candidate design-token source
files (*token*.json, *theme*.ts/js, tailwind.config.*, *.css, *.scss) and write
metadata.json + 10_design/token-sources.txt.

For full design/product extraction, URL analysis, Storybook scaffolding, or
multi-AI debate, run '/octo:extract' in Claude Code.

Arguments:
  directory               Local directory path to index (URL targets are unsupported)

Options:
  --mode MODE            Recorded metadata mode: design|product|both|auto (default: auto)
  --depth DEPTH          Recorded metadata depth: quick|standard|deep (default: standard)
  --output DIR           Output directory (default: ./octopus-extract)
  --ignore PATTERNS      Comma-separated glob patterns (reserved for compatibility)
  --multi-ai MODE        Provider availability check: auto|force|false (default: auto)
  --storybook BOOL       Deprecated in file-index mode (use '/octo:extract' in Claude Code)
  --with-debate          Deprecated/unsupported in file-index mode (exits with guidance)
  --debate-rounds NUM    Deprecated in file-index mode (use '/octo:extract' in Claude Code)
  --help                 Show this help message

Examples:
  core-extractor.sh ./my-app
  core-extractor.sh ./my-app --output ./results
  core-extractor.sh ./my-app --mode design --depth standard

EOF
}

# Parse command-line arguments
parse_args() {
  TARGET=""
  MODE="auto"
  DEPTH="standard"
  OUTPUT_DIR="${DEFAULT_OUTPUT_DIR}"
  STORYBOOK="true"
  MULTI_AI="auto"
  IGNORE_PATTERNS=""
  WITH_DEBATE="false"
  DEBATE_ROUNDS="2"

  while [[ $# -gt 0 ]]; do
    case $1 in
      --mode)
        MODE="$2"
        shift 2
        ;;
      --depth)
        DEPTH="$2"
        shift 2
        ;;
      --output)
        OUTPUT_DIR="$2"
        shift 2
        ;;
      --storybook)
        STORYBOOK="$2"
        shift 2
        ;;
      --multi-ai)
        MULTI_AI="$2"
        shift 2
        ;;
      --ignore)
        IGNORE_PATTERNS="$2"
        shift 2
        ;;
      --with-debate)
        WITH_DEBATE="true"
        shift
        ;;
      --debate-rounds)
        DEBATE_ROUNDS="$2"
        shift 2
        ;;
      --help|-h)
        usage
        exit 0
        ;;
      -*)
        log_error "Unknown option: $1"
        usage
        exit 1
        ;;
      *)
        if [[ -z "${TARGET}" ]]; then
          TARGET="$1"
        else
          log_error "Multiple targets specified. Only one target is allowed."
          exit 1
        fi
        shift
        ;;
    esac
  done

  if [[ -z "${TARGET}" ]]; then
    log_error "Target is required"
    usage
    exit 1
  fi
}

# Check if multi-AI providers are available
check_multi_ai_availability() {
  local codex_available=false
  local agy_available=false

  if command -v codex &> /dev/null; then
    codex_available=true
  fi

  if command -v agy &> /dev/null; then
    agy_available=true
  fi

  if [[ "${codex_available}" == "true" ]] && [[ "${agy_available}" == "true" ]]; then
    echo "both"
  elif [[ "${codex_available}" == "true" ]] || [[ "${agy_available}" == "true" ]]; then
    echo "partial"
  else
    echo "none"
  fi
}

# Validate target
validate_target() {
  local target="$1"

  if [[ "${target}" =~ ^https?:// ]]; then
    log_error "Deprecated/unsupported: URL token extraction is not supported by core-extractor.sh (local file-index mode only)."
    log_error "Run '/octo:extract ${target}' in Claude Code for full URL design/product extraction."
    return 2
  elif [[ -d "${target}" ]]; then
    # Directory target
    log_info "Target is a directory: ${target}" >&2
    if [[ ! -r "${target}" ]]; then
      log_error "Directory is not readable: ${target}"
      return 1
    fi
    echo "directory"
  elif [[ -f "${target}" ]]; then
    log_error "Target is a file. Please provide a local directory."
    return 1
  else
    log_error "Target does not exist: ${target}"
    return 1
  fi
}

# Setup output directory structure
setup_output_directory() {
  local output_dir="$1"
  local project_name="$2"
  local timestamp
  timestamp=$(date +"%Y%m%d_%H%M%S")

  local extraction_dir="${output_dir}/${project_name}/${timestamp}"

  mkdir -p "${extraction_dir}"/{00_intent,10_design,20_product,90_evidence}
  mkdir -p "${extraction_dir}/10_design/storybook"

  echo "${extraction_dir}"
}

# Generate extraction metadata
generate_metadata() {
  local extraction_dir="$1"
  local target="$2"
  local target_type="$3"
  local mode="$4"
  local depth="$5"
  local multi_ai_mode="$6"

  cat > "${extraction_dir}/metadata.json" <<EOF
{
  "version": "${EXTRACTION_VERSION}",
  "extraction": {
    "timestamp": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
    "target": "${target}",
    "targetType": "${target_type}",
    "mode": "${mode}",
    "depth": "${depth}"
  },
  "providers": {
    "multiAI": "${multi_ai_mode}",
    "consensusThreshold": ${CONSENSUS_THRESHOLD}
  }
}
EOF

  log_success "Generated metadata.json"
}

# Main extraction logic
main() {
  parse_args "$@"

  echo ""
  log_info "🐙 Claude Octopus - /octo:extract v${EXTRACTION_VERSION}"
  echo ""

  # Validate target (exits with clear deprecation guidance on URL targets)
  local target_type
  target_type=$(validate_target "${TARGET}") || exit $?

  if [[ "${WITH_DEBATE}" == "true" ]]; then
    log_error "Deprecated/unsupported: --with-debate is not supported in core-extractor.sh local file-index mode."
    log_error "Run '/octo:extract' in Claude Code for multi-AI token validation and debate."
    exit 2
  fi

  # Check multi-AI availability
  local multi_ai_availability
  multi_ai_availability=$(check_multi_ai_availability)

  if [[ "${MULTI_AI}" == "auto" ]]; then
    if [[ "${multi_ai_availability}" == "none" ]]; then
      log_warning "Multi-AI providers not detected. Running in single-provider mode."
      log_warning "For best results, run '/octo:setup' to configure Codex and Antigravity."
      MULTI_AI="false"
    else
      MULTI_AI="true"
    fi
  elif [[ "${MULTI_AI}" == "force" ]]; then
    if [[ "${multi_ai_availability}" == "none" ]]; then
      log_error "Cannot force multi-AI mode: No providers available."
      exit 1
    fi
    MULTI_AI="true"
  fi

  # Extract project name from target
  local project_name
  project_name=$(basename "${TARGET}")

  # Setup output directory
  local extraction_dir
  extraction_dir=$(setup_output_directory "${OUTPUT_DIR}" "${project_name}")
  log_success "Created output directory: ${extraction_dir}"

  # Generate metadata
  generate_metadata "${extraction_dir}" "${TARGET}" "${target_type}" "${MODE}" "${DEPTH}" "${MULTI_AI}"

  # Log extraction start
  echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") - Local file-index extraction started" > "${extraction_dir}/90_evidence/extraction-log.md"

  echo ""
  log_info "📋 File-Index Configuration"
  log_info "  Target: ${TARGET}"
  log_info "  Type: ${target_type} (local file-index mode)"
  log_info "  Mode: ${MODE}"
  log_info "  Depth: ${DEPTH}"
  log_info "  Multi-AI: ${MULTI_AI}"
  log_info "  Output: ${extraction_dir}"
  echo ""

  # Run local design-token source file indexing
  log_info "🚀 Indexing candidate design-token source files..."
  echo ""

  local token_manifest="${extraction_dir}/10_design/token-sources.txt"
  local raw_manifest="${token_manifest}.raw"
  local find_status=0
  find -H "${TARGET}" -maxdepth 4 \
    \( -type d \( -name "node_modules" -o -name ".git" \) -prune \) -o \
    \( -type f \
       \( -name "*token*.json" -o -name "*theme*.ts" -o -name "*theme*.js" \
          -o -name "tailwind.config.*" -o -name "*.css" -o -name "*.scss" \) \
       -print \) \
    > "${raw_manifest}" || find_status=$?
  sort "${raw_manifest}" > "${token_manifest}"
  rm -f "${raw_manifest}"
  local found_count
  found_count=$(wc -l < "${token_manifest}" | tr -d ' ')
  if [[ "${find_status}" -ne 0 ]]; then
    log_error "Design-token scan failed (find exited ${find_status}); indexed ${found_count} partial candidate file(s) in ${token_manifest}"
    echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") - Local file-index extraction incomplete (find exited ${find_status}, ${found_count} partial candidate file(s))" >> "${extraction_dir}/90_evidence/extraction-log.md"
    return "${find_status}"
  fi
  log_info "Indexed ${found_count} candidate design-token source file(s) in ${token_manifest}"
  echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") - Local file-index extraction completed (${found_count} candidate file(s))" >> "${extraction_dir}/90_evidence/extraction-log.md"
  log_success "✅ Local file-index extraction completed"

  echo ""
  log_info "📁 Results saved to: ${extraction_dir}"
  log_info "ℹ For full design/product extraction and debate, run '/octo:extract' in Claude Code."
  echo ""
}

# Run main function
main "$@"

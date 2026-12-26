#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
BENCHMARK_DIR="$PLUGIN_DIR/data/benchmarks"
CSV_PATH="$BENCHMARK_DIR/bullshitbench-v2-leaderboard.csv"
MANIFEST_PATH="$BENCHMARK_DIR/bullshitbench-v2-manifest.json"
UPSTREAM_REPO="https://github.com/petergpt/bullshit-benchmark"
UPSTREAM_RAW="https://raw.githubusercontent.com/petergpt/bullshit-benchmark"

mkdir -p "$BENCHMARK_DIR"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat << EOF
Usage: $(basename "$0")

Refreshes the checked-in BullshitBench v2 snapshot from upstream raw GitHub
sources, validates the normalized CSV schema, and leaves the diff for review.
EOF
    exit 0
fi

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/octopus-benchmarks.XXXXXX")"
trap 'rm -rf "$tmp_dir" "$CSV_PATH.tmp" "$MANIFEST_PATH.tmp"' EXIT

raw_csv="$tmp_dir/leaderboard_with_launch.csv"
raw_manifest="$tmp_dir/manifest.json"

# Take both files from one commit, so the date always describes these rows.
revision="$(git ls-remote "$UPSTREAM_REPO" refs/heads/main | cut -f1)"
if [[ ! "$revision" =~ ^[0-9a-f]{40}$ ]]; then
    echo "Could not resolve the upstream benchmark revision." >&2
    exit 1
fi
UPSTREAM_CSV_URL="$UPSTREAM_RAW/$revision/data/v2/latest/leaderboard_with_launch.csv"
UPSTREAM_MANIFEST_URL="$UPSTREAM_RAW/$revision/data/v2/latest/manifest.json"
new_csv="$tmp_dir/new.csv"
new_manifest="$tmp_dir/new.json"

curl -fsSL "$UPSTREAM_CSV_URL" -o "$raw_csv"
curl -fsSL "$UPSTREAM_MANIFEST_URL" -o "$raw_manifest"

python3 - "$raw_csv" "$new_csv" <<'PY'
import csv
import sys

raw_path, out_path = sys.argv[1:3]
with open(raw_path, newline="") as fh:
    reader = csv.DictReader(fh)
    if not reader.fieldnames:
        raise SystemExit("upstream leaderboard has no header")
    fields = set(reader.fieldnames)
    old_schema = {"provider", "model", "reasoning", "clear_pushback_rate", "accepted_nonsense_rate"}
    new_schema = {"org", "model", "reasoning", "green_rate", "red_rate"}
    if not old_schema.issubset(fields) and not new_schema.issubset(fields):
        required = sorted(old_schema | new_schema)
        missing = [field for field in required if field not in fields]
        raise SystemExit(f"upstream leaderboard missing compatible columns: {', '.join(missing)}")
    rows = list(reader)

def normalize_model(value):
    value = (value or "").strip()
    if not value:
        return ""
    value = value.split("@", 1)[0]
    return value.rsplit("/", 1)[-1]

with open(out_path, "w", newline="") as fh:
    writer = csv.DictWriter(
        fh,
        fieldnames=[
            "provider",
            "model",
            "reasoning",
            "clear_pushback_rate",
            "accepted_nonsense_rate",
            "source",
        ],
        lineterminator="\n",
    )
    writer.writeheader()
    for row in rows:
        provider = (row.get("provider") or row.get("org") or "").strip()
        model = normalize_model(row.get("model_base") or row.get("model"))
        reasoning = (row.get("reasoning") or "").strip()
        clear_pushback_rate = (row.get("clear_pushback_rate") or row.get("green_rate") or "").strip()
        accepted_nonsense_rate = (row.get("accepted_nonsense_rate") or row.get("red_rate") or "").strip()
        if not (provider and model and reasoning and clear_pushback_rate and accepted_nonsense_rate):
            continue
        writer.writerow(
            {
                "provider": provider,
                "model": model,
                "reasoning": reasoning,
                "clear_pushback_rate": clear_pushback_rate,
                "accepted_nonsense_rate": accepted_nonsense_rate,
                "source": "bullshitbench-v2",
            }
        )
PY

header="$(head -n 1 "$new_csv")"
expected="provider,model,reasoning,clear_pushback_rate,accepted_nonsense_rate,source"
if [[ "$header" != "$expected" ]]; then
    echo "Unexpected benchmark CSV columns." >&2
    echo "Expected: $expected" >&2
    echo "Actual:   $header" >&2
    exit 1
fi

# Use upstream's publication time, so refetching old data cannot make it look new.
generated_at="$(jq -er '.generated_at_utc | fromdate | todate' "$raw_manifest")" || {
    echo "Upstream manifest has no valid generated_at_utc." >&2
    exit 1
}
jq \
    --arg generated_at "$generated_at" \
    --arg source_url "$UPSTREAM_CSV_URL" \
    --arg manifest_url "$UPSTREAM_MANIFEST_URL" \
    '.snapshot_generated_at = $generated_at
     | .source_url = $source_url
     | .manifest_url = $manifest_url' \
    "$MANIFEST_PATH" > "$new_manifest"

# Write both files beside their targets first, so a failed write leaves the old
# pair alone. If only the second rename fails, put the old rows back.
cp "$new_csv" "$CSV_PATH.tmp"
cp "$new_manifest" "$MANIFEST_PATH.tmp"
cp "$CSV_PATH" "$tmp_dir/old.csv"
mv -f "$CSV_PATH.tmp" "$CSV_PATH"
if ! mv -f "$MANIFEST_PATH.tmp" "$MANIFEST_PATH"; then
    cp "$tmp_dir/old.csv" "$CSV_PATH"
    echo "Could not replace the benchmark manifest; restored the previous data." >&2
    exit 1
fi

echo "Updated $CSV_PATH"
echo "Updated $MANIFEST_PATH"

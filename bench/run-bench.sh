#!/bin/bash
# Runs qg's codex-review.sh for every model x mode on a fresh copy of the
# fixture. Within a mode the models run in parallel (same conditions).
set -uo pipefail
BENCH="$(cd "$(dirname "$0")" && pwd)"
QG="$(cd "$BENCH/.." && pwd)"
MODELS=(${MODELS:-gpt-6.1-sol gpt-6.2-sol gpt-6.2-astra})
MODES=(${MODES:-quick standard full})
RUN_ID="${RUN_ID:-r1}"
OUT="$BENCH/results/$RUN_ID"
# Fixtures are built outside this checkout: the read-only sandbox can still
# read parent directories, and the answer keys must not be in one of them.
WORK="${BENCH_WORK:-$(cd "${TMPDIR:-/tmp}" && pwd)/qg-bench-repos}"
mkdir -p "$OUT"
# score.sh picks the answer key from this.
printf '%s\n' "${FIXTURE:-make-fixture.sh}" > "$OUT/fixture"

run_one() {
  local model="$1" mode="$2" tag="$mode--$1" repo
  repo="$WORK/$RUN_ID/$tag/orders-service"
  "$BENCH/${FIXTURE:-make-fixture.sh}" "$repo"
  local start end rc
  start=$(date +%s)
  (
    cd "$repo" || exit 1
    env QG_MODEL_QUICK="$model" QG_MODEL_STANDARD="$model" QG_MODEL_FULL="$model" \
      "$QG/scripts/codex-review.sh" "--$mode" --label "orders-service changes"
  ) >"$OUT/$tag.out" 2>"$OUT/$tag.err"
  rc=$?
  end=$(date +%s)
  local gd; gd=$(git -C "$repo" rev-parse --absolute-git-dir)
  cp "$gd/quality-gate-review-latest.md.stdout" "$OUT/$tag.jsonl" 2>/dev/null
  printf '%s\t%s\t%s\t%s\n' "$mode" "$model" "$rc" "$((end - start))" >> "$OUT/timings.tsv"
}

for mode in "${MODES[@]}"; do
  echo "[$(date +%T)] mode=$mode start"
  for model in "${MODELS[@]}"; do run_one "$model" "$mode" & done
  wait
  echo "[$(date +%T)] mode=$mode done"
done
echo "ALL DONE"

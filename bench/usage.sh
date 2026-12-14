#!/bin/bash
# Per-run wall time, effective model/effort and token usage, read from the
# Codex session logs (parent + reviewer child) of each review thread.
set -uo pipefail
R="$(cd "$(dirname "$0")" && pwd)/results/${RUN_ID:-r1}"
# Codex files its session logs by local date; set CODEX_SESS_DIR to read the
# logs of a benchmark that ran on another day.
D="${CODEX_SESS_DIR:-$HOME/.codex/sessions/$(date +%Y/%m/%d)}"
{
printf 'run\tsecs\tmodel/effort\tinput\tcached\tuncached\toutput\treasoning\n'
sort -k1,1 -k2,2 "$R/timings.tsv" | while IFS=$'\t' read -r mode model rc secs; do
  tid=$(jq -r 'select(.type=="thread.started")|.thread_id' "$R/$mode--$model.jsonl" 2>/dev/null | head -1)
  files=()
  if [ -n "$tid" ]; then
    while IFS= read -r f; do files+=("$f"); done < <(grep -l "$tid" "$D"/*.jsonl 2>/dev/null)
  fi
  # bash 3.2 cannot expand an empty array under `set -u`.
  if [ "${#files[@]}" -eq 0 ]; then
    printf '%s\t%s\t%s\n' "$mode/$model" "$secs" "no session log in $D"
    continue
  fi
  ctx=$(for f in "${files[@]}"; do jq -r 'select(.type=="turn_context")|.payload|"\(.model)/\(.effort)"' "$f"; done | sort -u | tr '\n' ' ')
  tok=$(for f in "${files[@]}"; do
          jq -c 'select(.payload.type=="token_count" and .payload.info!=null)|.payload.info.total_token_usage' "$f" | tail -1
        done | jq -rs '[ (map(.input_tokens)|add), (map(.cached_input_tokens)|add),
                         (map(.input_tokens-.cached_input_tokens)|add),
                         (map(.output_tokens)|add), (map(.reasoning_output_tokens)|add) ] | @tsv')
  printf '%s\t%s\t%s\t%s\n' "$mode/$model" "$secs" "$ctx" "$tok"
done
} | tee "$R/usage.tsv" | column -t -s $'\t'

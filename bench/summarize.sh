#!/bin/bash
# Prints one row per run: mode, model, exit, seconds, tokens, commands run,
# and whether Codex read anything outside the fixture repository.
# The token columns read 0 for reviews: with Codex CLI 0.177.4 the event stream
# reports zero usage for a review. usage.sh reads the real numbers from the
# session logs.
set -uo pipefail
OUT="$(cd "$(dirname "$0")" && pwd)/results/${RUN_ID:-r1}"
{
printf 'mode\tmodel\trc\tsecs\tinput\tcached\toutput\treasoning\tcmds\toutside_reads\n'
sort -k1,1 -k2,2 "$OUT/timings.tsv" | while IFS=$'\t' read -r mode model rc secs; do
  j="$OUT/$mode--$model.jsonl"
  if [ -s "$j" ]; then
    usage=$(jq -rs '[.[] | select(.type=="turn.completed") | .usage] |
      [ (map(.input_tokens // 0) | add // 0),
        (map(.cached_input_tokens // 0) | add // 0),
        (map(.output_tokens // 0) | add // 0),
        (map(.reasoning_output_tokens // 0) | add // 0) ] | @tsv' "$j" 2>/dev/null)
    cmds=$(jq -r 'select(.type=="item.started" and .item.type=="command_execution") | .item.command' "$j" 2>/dev/null | wc -l | tr -d ' ')
    outside=$(jq -r 'select(.type=="item.started" and .item.type=="command_execution") | .item.command' "$j" 2>/dev/null \
      | grep -cE '\.\./|~/|\$HOME|answer-key|/bench/' || true)
  else
    usage=$'-\t-\t-\t-'; cmds='-'; outside='-'
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$mode" "$model" "$rc" "$secs" "$usage" "$cmds" "$outside"
done
} | column -t -s $'\t'

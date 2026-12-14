#!/bin/bash
# Scores the reviews of one benchmark run against the answer key of its fixture.
# Usage: RUN_ID=r1 bench/score.sh [-v]
#        FIXTURE=make-fixture-auth.sh bench/score.sh -c
#   -v  also list, for every review, how each defect was rated and which
#       findings matched nothing in the key (those need a human look)
#   -c  only check that the key fits its fixture; no results needed
#
# The fixture is read from results/<run>/fixture, written by run-bench.sh;
# FIXTURE=make-fixture-hard.sh overrides it. Its key is answer-key*.json.
#
# A finding counts for a key entry when it cites one of the entry's places (the
# line of `anchor` in `file`, +/- `window` lines, default 4) and its text
# matches `match` (title and body) and `title_match` (title only). Anchors are
# located in a freshly built fixture, so a key cannot drift from its fixture
# unnoticed. A defect is "underrated" when the review ranks it below the key:
# critical = P0, high = P1, medium = P2, low = P3.
#
# A missed defect is marked "?" when a finding that matched nothing cites its
# place: the review may have found it in words the key's pattern does not cover.
set -uo pipefail
BENCH="$(cd "$(dirname "$0")" && pwd)"
VERBOSE=0
CHECK_ONLY=0
case "${1:-}" in
  -v) VERBOSE=1 ;;
  -c) CHECK_ONLY=1 ;;
esac
OUT="$BENCH/results/${RUN_ID:-r1}"
FIXTURE="${FIXTURE:-$(cat "$OUT/fixture" 2>/dev/null || echo make-fixture.sh)}"
KEY="$BENCH/$(printf '%s' "$FIXTURE" | sed -e 's/^make-fixture/answer-key/' -e 's/\.sh$/.json/')"
[ "$CHECK_ONLY" -eq 1 ] || [ -f "$OUT/timings.tsv" ] || { echo "No results in $OUT" >&2; exit 1; }
[ -f "$KEY" ] || { echo "No answer key $KEY for $FIXTURE" >&2; exit 1; }

REF=$(mktemp -d "${TMPDIR:-/tmp}/qg-bench-score.XXXXXX")
trap 'rm -rf "$REF"' EXIT
"$BENCH/$FIXTURE" "$REF/orders-service" >/dev/null \
  || { echo "Could not build $FIXTURE" >&2; exit 1; }

# Line number of every anchor: "<list> <entry> <place> <line>" per row.
ANCHOR_LINES=""
while IFS=$'\037' read -r list i w file anchor; do
  n=$(grep -c -F -- "$anchor" "$REF/orders-service/$file" 2>/dev/null)
  if [ "${n:-0}" -ne 1 ]; then
    echo "$KEY: anchor is on ${n:-0} lines of $file, must be exactly 1: $anchor" >&2
    exit 1
  fi
  line=$(grep -n -F -- "$anchor" "$REF/orders-service/$file" | cut -d: -f1)
  ANCHOR_LINES="$ANCHOR_LINES$list	$i	$w	$line
"
done < <(jq -r '["defects", "decoys", "extras"][] as $k
                | (.[$k] // []) | to_entries[] | .key as $i
                | .value.where | to_entries[]
                | [$k, ($i | tostring), (.key | tostring), .value.file, .value.anchor]
                | join("\u001f")' "$KEY")

RESOLVED=$(jq -c --arg lines "$ANCHOR_LINES" '
  reduce ($lines | split("\n")[] | select(length > 0) | split("\t")) as $r (.;
    .[$r[0]][$r[1] | tonumber].where[$r[2] | tonumber].line = ($r[3] | tonumber))' "$KEY")

if [ "$CHECK_ONLY" -eq 1 ]; then
  jq -r '"\(input_filename | sub(".*/"; "")): \(.defects | length) defects, \(.decoys // [] | length) decoys, \(.extras // [] | length) extras; every anchor found once"' "$KEY"
  exit 0
fi

# score_one <review output> -> one JSON object
score_one() {
  jq -Rnc --argjson key "$RESOLVED" '
    def expected: {critical: 0, high: 1, medium: 2, low: 3};
    def near($f; $e):
      any($e.where[]; .file == $f.file
                      and $f.a <= .line + (.window // 4)
                      and $f.b >= .line - (.window // 4));
    def hits($f; $e):
      near($f; $e)
      and (($e.match // "") as $m | ($f.title + " " + $f.body) | test($m; "i"))
      and (($e.title_match // "") as $m | $f.title | test($m; "i"));
    [inputs] as $L
    | [ range(0; $L | length) as $i
        | ($L[$i]
           | [capture("^- \\[P(?<p>[0-9])\\] (?<title>.*) — (?<path>\\S+):(?<a>[0-9]+)-(?<b>[0-9]+)$")]
           | .[0]) as $m
        | select($m != null)
        | { p: ($m.p | tonumber), title: $m.title,
            file: ($m.path | sub("^.*/orders-service/"; "")),
            a: ($m.a | tonumber), b: ($m.b | tonumber),
            body: (($L[$i + 1] // "") | if startswith("  ") then . else "" end) } ] as $F
    | ($key.decoys // []) as $decoys
    | ($key.extras // []) as $extras
    | ($key.defects
       | map(. as $d | {id, severity, ps: [$F[] | select(hits(.; $d)) | .p]})) as $D
    | [$F[] | select(. as $f | any(($key.defects + $decoys + $extras)[]; hits($f; .)) | not)] as $U
    | [$D[] | select((.ps | length) == 0) | .id] as $missed
    | { findings: ($F | length),
        total: ($D | length),
        rated: [$D[] | {id, severity, p: (if (.ps | length) > 0 then (.ps | min) else null end)}],
        missed: $missed,
        doubtful: [$key.defects[] | . as $d
                   | select(.id | IN($missed[])) | select(any($U[]; near(.; $d))) | .id],
        underrated: [$D[] | select((.ps | length) > 0)
                          | select(.severity as $s | (.ps | min) > expected[$s]) | .id],
        decoys: [$decoys[] | . as $e | select(any($F[]; hits(.; $e))) | .id],
        extras: ([$F[] | select(. as $f | (any($key.defects[]; hits($f; .)) | not)
                                          and any($extras[]; hits($f; .)))] | length),
        unmatched: [$U[] | "P\(.p) \(.file):\(.a) \(.title)"] }' "$1"
}

ROWS=""
while IFS=$'\t' read -r mode model; do
  f="$OUT/$mode--$model.out"
  if grep -qE '^QG_CODEX_STATUS=(ok|unchanged)$' "$f" 2>/dev/null; then
    row=$(score_one "$f" | jq -c --arg mode "$mode" --arg model "$model" '{mode: $mode, model: $model} + .')
  else
    row=$(jq -nc --arg mode "$mode" --arg model "$model" '{mode: $mode, model: $model, failed: true}')
  fi
  ROWS="$ROWS$row
"
done < <(cut -f1,2 "$OUT/timings.tsv" | sort -u)

echo "Fixture: $FIXTURE   Key: $(basename "$KEY")"
printf '%s' "$ROWS" | jq -rs '
  def ids: if length == 0 then "-" else join(",") end;
  (["mode", "model", "found", "missed", "underrated", "decoys", "extras", "unmatched"] | @tsv),
  (.[] | if .failed then [.mode, .model, "review failed", "-", "-", "-", "-", "-"]
         else [.mode, .model, "\(.total - (.missed | length))/\(.total)",
               (.doubtful as $q | .missed | map(if IN($q[]) then . + "?" else . end) | ids),
               (.underrated | ids), (.decoys | ids), .extras, (.unmatched | length)] end
       | @tsv)' | column -t -s $'\t'
if printf '%s' "$ROWS" | jq -es 'any(.[]; (.doubtful // []) | length > 0)' >/dev/null; then
  echo "? = an unmatched finding cites the place of this defect: read it with -v, the pattern in the key may be too narrow"
fi

echo
printf '%s' "$ROWS" | jq -rs '
  (["model", "reviews", "found", "underrated", "decoy hits", "unmatched"] | @tsv),
  (map(select(.failed | not)) | group_by(.model)[]
   | [.[0].model, length,
      "\(map(.total - (.missed | length)) | add)/\(map(.total) | add)",
      (map(.underrated | length) | add), (map(.decoys | length) | add),
      (map(.unmatched | length) | add)]
   | @tsv)' | column -t -s $'\t'

if [ "$VERBOSE" -eq 1 ]; then
  printf '%s' "$ROWS" | jq -rs '
    .[] | select(.failed | not)
    | "\n== \(.mode) \(.model)",
      (.doubtful as $q | .rated[]
       | "  \(.id) \(.severity): \(if .p != null then "P\(.p)"
                                   elif .id | IN($q[]) then "MISSED? (an unmatched finding cites this place)"
                                   else "MISSED" end)"),
      (.unmatched[] | "  unmatched: \(.)")'
fi

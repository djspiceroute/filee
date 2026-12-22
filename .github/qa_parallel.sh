#!/bin/bash
# CI's QA run: the suites given, 3 at a time on 1 Mac (each has its own home, fixtures, pasteboard and Filee; most of a suite is
# waiting for the window to settle). budgets measures, so it runs alone first. Every suite runs, then the failures count.
#   .github/qa_parallel.sh browse clash …      QA_JOBS=1 runs them one by one
set -uo pipefail
cd "$(dirname "$0")/.."
export LOGS
LOGS=$(mktemp -d)

one() {
  python3 qa.py --only "$1" > "$LOGS/$1.log" 2>&1 || touch "$LOGS/$1.failed"
  # In 1 write, so 2 suites' lines don't mix.
  echo "$(cat "$LOGS/$1.log")"
}
export -f one

rest=()
for suite in "$@"; do
  if [ "$suite" = budgets ]; then one budgets; else rest+=("$suite"); fi
done
if [ ${#rest[@]} -gt 0 ]; then
  # Longest first, so the last one to start is a short one.
  order=" ux settings browse ops queue workspaces cloud info quick search compare recovery sorts sizes verify menuicons rename "
  for suite in $order; do
    case " ${rest[*]} " in *" $suite "*) echo "$suite" ;; esac
  done > "$LOGS/order"
  for suite in "${rest[@]}"; do
    case "$order" in *" $suite "*) ;; *) echo "$suite" ;; esac
  done >> "$LOGS/order"
  xargs -P "${QA_JOBS:-3}" -I{} bash -c 'one "$1"' _ {} < "$LOGS/order"
fi

failed=$(cd "$LOGS" && ls -- *.failed 2>/dev/null | sed 's/\.failed$//' | tr '\n' ' ')
if [ -n "$failed" ]; then
  echo "::error::QA suites failed: $failed"
  exit 1
fi
echo "All $# suites passed."

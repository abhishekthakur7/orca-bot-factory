#!/usr/bin/env bash
# Improver precheck: new feedback, or an incident since the last run.
. "$(dirname "$0")/lib.sh"
fb="$(gh issue list -R "$FACTORY_REPO" --state open --label factory:feedback --json number --jq length)"
fbp="$(gh pr list -R "$FACTORY_REPO" --state open --label factory:feedback --json number --jq length)"
[ $((fb + fbp)) -gt 0 ] && exit 0
last="$(cat "$STATE_DIR/improver-last" 2>/dev/null || echo 1970-01-01T00:00:00Z)"
# A line that is not valid JSON is skipped (#246), as in has-medic.sh: jq would exit 5, read by the tick as "no work" forever.
n="$(jq -rR --arg s "$last" 'try (fromjson | select(.time > $s and (.result|test("^(stuck|needs-human|noship|fail|blocked|revert)")))) | .ref' "$RUNS" 2>/dev/null | wc -l | tr -d ' ')"
[ "$n" -gt 0 ] || exit 1

#!/usr/bin/env bash
# Precheck that picks the model along a fallback chain: lane.sh <chain> <this station's model> [precheck command...]
#   chain: models in order of preference, e.g. fable,codex,opus. The station runs when every model before it is out of limit
#   and its own model is not; when every model is out (a limit with no reset time ends after FACTORY_CODEX_PROBE_MIN minutes), none runs.
#   Then runs the precheck command, if any. Every model other than codex, omp and cursor runs on Claude and stops at the account's limit;
#   omp (OMP on an Anthropic API key) is never limited; cursor is out at a limit error (cursor-limited.sh exit 0) and rests when its CLI
#   is missing or its last runs failed (exit 4); both mean "not cursor" here. Exit 3, a plan that refuses named models, is not
#   read here: a lane does not know its model.
# The old form still works: lane.sh codex|fallback [command...] = chain codex,opus.
here="$(dirname "$0")"
case "${1:-}" in
codex) set -- codex,opus codex "${@:2}" ;;
fallback) set -- codex,opus opus "${@:2}" ;;
esac
chain="${1:?chain, e.g. fable,codex,opus}"; mine="${2:?model of this station}"; shift 2
limited() { case "$1" in omp) return 1 ;; codex) "$here/codex-limited.sh" ;; cursor) "$here/cursor-limited.sh" || [ $? = 4 ] ;; fable) "$here/fable-limited.sh" ;; *) "$here/claude-limited.sh" account ;; esac; }
IFS=, read -r -a models <<<"$chain"
found=0
for m in "${models[@]}"; do
	if [ "$m" = "$mine" ]; then
		found=1
		! limited "$m" 2>/dev/null || exit 1
		break
	fi
	limited "$m" 2>/dev/null || exit 1 # an earlier model is still usable: not this station's turn
done
[ "$found" = 1 ] || exit 2
[ "$#" -gt 0 ] || exit 0
exec "$@"

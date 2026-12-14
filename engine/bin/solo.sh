#!/usr/bin/env bash
# Precheck wrapper: solo.sh <other station key> <precheck command...>
# Exit 1 while the other station holds a Nhịp lease (its run is going), else runs the precheck. The two check lanes
# (check: Fable for large PRs, check-small: Sonnet for size:small) share one QA guest (FACTORY_VM_MAX=1), so only one runs at a time.
. "$(dirname "$0")/lib.sh"
other="${1:?other station key}"; shift
[ ! -f "$STATE_DIR/nhip/$other.lease" ] || exit 1
[ "$#" -gt 0 ] || exit 0
exec "$(dirname "$0")/$1" "${@:2}"

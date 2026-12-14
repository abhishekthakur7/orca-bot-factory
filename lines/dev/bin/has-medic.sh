#!/usr/bin/env bash
# Medic precheck: a blocked merge (at ship, or a review/QA `conflict` verdict, #170), a failed release, or a gate failure on an approved PR since the last run.
# Sign-in lost (#128): `blocked:auth`/`blocked:remote` from bot-workspace.sh, once per outage. The Medic reports and creates
# $STATE/auth-reported; when git and gh work again bot-workspace.sh writes the time to $STATE/auth-cleared and removes the mark,
# and only lines newer than auth-cleared count, so the lines of a past outage never call the Medic again.
# Nhịp (#118): new errors in nhip/error.log, or a lease released for passing its TTL or a run that never started (run forgot `lease.sh done`, run died).
# A dead build claim (#223, dead-claims.sh): an issue or PR left at factory:building by a builder run that died.
. "$(dirname "$0")/lib.sh"
# medic-last: when the last Medic run started (#246): bot-workspace.sh writes medic-start, the Medic copies it here when done, so an
# incident logged while a Medic run was going is newer than the stamp and wakes the next run. Whole seconds, so the stamp's own second
# counts too (>=): an incident in the run's first second is replayed once, and cleared by the next run, which starts later.
last="$(cat "$STATE_DIR/medic-last" 2>/dev/null || echo 1970-01-01T00:00:00Z)"
reported="$([ -e "$STATE_DIR/auth-reported" ] && echo yes || echo no)"
cleared="$(cat "$STATE_DIR/auth-cleared" 2>/dev/null || echo 1970-01-01T00:00:00Z)"
# No runs.jsonl yet means 0 for the same reason: jq on a missing file exits 2.
# Each line is parsed on its own (-R, try): a line that is not valid JSON is skipped (#246), or jq would exit 5 and the tick would
# read it as "no work" on every tick from then on, since the file is append-only.
n=0; [ ! -f "$RUNS" ] || n="$(jq -rR --arg s "$last" --arg r "$reported" --arg c "$cleared" 'try (fromjson | select(.time >= $s and (if (.result|test("^blocked:(auth|remote)$")) then ($r=="no" and .time > $c) else ((.station=="shipper" and (.result|startswith("blocked"))) or ((.station=="review" or .station=="qa") and .result=="blocked:merge") or (.station=="release" and (.result | IN("fail","failed","rolled-back"))) or (.station=="nhip" and (.result=="lease-ttl" or .result=="lease-unstarted"))) end))) | .ref' "$RUNS" 2>/dev/null | wc -l | tr -d ' ')"
# Only lines starting with an ISO time (tick.sh's err()); a stray line without a time must not count as a new error forever.
# No error.log yet (Nhịp never failed) means 0: awk on a missing file exits 2, and with pipefail the precheck would fail forever.
e=0; [ ! -f "$STATE_DIR/nhip/error.log" ] || e="$(awk -v s="$last" '$1 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T/ && $1 >= s' "$STATE_DIR/nhip/error.log" | wc -l | tr -d ' ')"
[ $((n + e)) -eq 0 ] || exit 0
# Last, as it reads GitHub. Its errors mean no work this hour (exit 1, never 2: #167).
"$(dirname "$0")/dead-claims.sh" >/dev/null || exit 1

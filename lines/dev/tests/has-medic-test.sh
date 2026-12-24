#!/usr/bin/env bash
# Tests has-medic.sh in a temp repo (never touches the real $STATE). Run when the Medic precheck changes:
# bash factory/tests/has-medic-test.sh
set -Eeuo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git -C "$tmp" init -q && cp -R "$src" "$tmp/factory" || { echo "setup failed: the throwaway repo" >&2; exit 2; }
cd "$tmp"
st="$(git rev-parse --path-format=absolute --git-common-dir)/factory"
fail() { echo "FAIL: $*" >&2; exit 1; }
# Fake gh: GitHub has nothing at factory:building, so dead-claims.sh finds no dead claim (#223) and the test stays offline.
gh() { echo "[]" | jq -r "${@: -1}"; }; export -f gh
rc() { local r=0; factory/bin/has-medic.sh >/dev/null 2>&1 || r=$?; echo "$r"; }
mkdir -p "$st/nhip"
# K1: no nhip/error.log and nothing else → 1 (no work), never 2.
[ "$(rc)" = 1 ] || fail "K1: a missing error.log with no other incident must exit 1"
# K3: a new timestamped error in error.log → 0.
echo "$(date -u +%FT%TZ) factory: error 1 at tick.sh:1: boom" > "$st/nhip/error.log"
[ "$(rc)" = 0 ] || fail "K3: a new error in error.log must exit 0"
# A line without a time does not count.
echo "stray line" > "$st/nhip/error.log"
[ "$(rc)" = 1 ] || fail "a line without a time must not count"
# K2: error.log missing but a blocked shipper run → 0.
rm "$st/nhip/error.log"
printf '{"time":"%s","station":"shipper","result":"blocked:merge","ref":"#1"}\n' "$(date -u +%FT%TZ)" > "$st/runs.jsonl"
[ "$(rc)" = 0 ] || fail "K2: a blocked merge without error.log must exit 0"
# #246 part 1: a line that is not valid JSON is skipped, never exit 5 ("no work" to the tick, forever).
printf '{"time":"%s","station":"shipper","result":"blocked:merge","ref":"#1"}\n{"time":"2026-12-0\n' "$(date -u +%FT%TZ)" > "$st/runs.jsonl"
[ "$(rc)" = 0 ] || fail "#246 K1: a real incident followed by a bad line must exit 0"
printf '{"time":"2026-12-0\n' > "$st/runs.jsonl"
[ "$(rc)" = 1 ] || fail "#246 K2: only a bad line must exit 1"
# #246 part 2: medic-last is the time the last Medic run started (medic-start, copied when it ends).
start=2026-12-02T08:00:00Z
printf '{"time":"2026-12-02T07:59:00Z","station":"shipper","result":"blocked:merge","ref":"#1"}\n' > "$st/runs.jsonl"
echo "$start" > "$st/medic-start"
printf '{"time":"2026-12-02T08:16:10Z","station":"review","result":"blocked:merge","ref":"#2"}\n' >> "$st/runs.jsonl"   # logged during the run
cp "$st/medic-start" "$st/medic-last"   # the run ends (PLAYBOOK §Medic)
[ "$(rc)" = 0 ] || fail "#246 part 2 K1: a conflict logged during a Medic run must wake the next one"
head -1 "$st/runs.jsonl" > "$st/runs.tmp" && mv "$st/runs.tmp" "$st/runs.jsonl"
[ "$(rc)" = 1 ] || fail "#246 part 2 K2: no incident after the last Medic run started must exit 1"
# #246 review 2: stamps are whole seconds; a conflict logged in the run's very first second still wakes the next run, once.
printf '{"time":"%s","station":"review","result":"blocked:merge","ref":"#3"}\n' "$start" >> "$st/runs.jsonl"   # same second as the start
[ "$(rc)" = 0 ] || fail "#246 part 2: a conflict in the Medic run's start second must wake the next run"
echo 2026-12-02T08:30:00Z > "$st/medic-last"   # a later, incident-free Medic run started and ended
[ "$(rc)" = 1 ] || fail "#246 part 2: a later Medic run clears the start-second conflict"
echo "ok"

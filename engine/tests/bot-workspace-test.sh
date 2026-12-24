#!/usr/bin/env bash
# Tests the sign-in check of bot-workspace.sh (#128) with a fake gh and a local origin, on a copy of factory/ in a temp repo.
# Run when bot-workspace.sh or has-medic.sh changes: bash factory/tests/bot-workspace-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q --bare "$tmp/origin.git"
git init -q -b main "$tmp/repo" && git -C "$tmp/repo" remote add origin "$tmp/origin.git" || { echo "setup failed: the throwaway repo" >&2; exit 2; }
cp -R "$src" "$tmp/repo/factory"
sed -i.bak "s|^FACTORY_MAIN_CHECKOUT=.*|FACTORY_MAIN_CHECKOUT=\"$tmp/repo\"|" "$tmp/repo/factory/config.sh"; rm -f "$tmp/repo/factory/config.sh.bak"
# Model limits are not under test: tick.sh must not ask the real machine.
printf '#!/bin/sh\nexit 1\n' >"$tmp/repo/factory/bin/fable-limited.sh"; printf '#!/bin/sh\nexit 1\n' >"$tmp/repo/factory/bin/codex-limited.sh"; printf '#!/bin/sh\nexit 1\n' >"$tmp/repo/factory/bin/claude-limited.sh"
export FACTORY_DISK_SWEEP=0 TART=/usr/bin/false TART_HOME="$tmp/tart" # tick.sh would start disk-sweep.sh in the background, on the real tart guests
# origin/main carries factory/, so lease.sh goes through the real ledger launcher, as in a real run.
git -C "$tmp/repo" add -A >/dev/null && git -C "$tmp/repo" -c user.name=t -c user.email=t@t commit -q -m init && git -C "$tmp/repo" push -q origin main
git -C "$tmp/repo" fetch -q origin
bin="$tmp/repo/factory/bin"; runs="$tmp/repo/.git/factory/runs.jsonl"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
# The fake gh prints the error in the multi-line shape of the real gh (2.63): the first line is the host, the "X …" line is the error.
gh() { [ -z "${GH_FAIL:-}" ] || { printf '%s\n' github.com "  X Failed to log in to github.com using token (GH_TOKEN)" "  - Active account: true" "  - The token in GH_TOKEN is invalid: ghp_SECRET123" >&2; return 1; }; }
export -f gh
export AUTH_TIMEOUT_CMD=   # so the fake gh (a shell function) can run, not wrapped by timeout
nruns() { [ -f "$runs" ] && wc -l <"$runs" | tr -d ' ' || echo 0; }
nwt() { git -C "$tmp/repo" worktree list | wc -l | tr -d ' '; }

# K3: signed in as usual → prints the worktree path, adds no line to runs.jsonl.
before="$(nruns)"
out="$("$bin/bot-workspace.sh" review 2>/dev/null)"; rc=$?
check "K3 exit 0" 0 "$rc"; check "K3 has a worktree" yes "$([ -d "$out" ] && echo yes || echo no)"
check "K3 writes no log line" "$before" "$(nruns)"

# K1: gh lost its sign-in → non-zero exit, exactly one blocked:auth line, no worktree, no token leaked.
wt="$(nwt)"; : >"$runs"
err="$(GH_FAIL=1 "$bin/bot-workspace.sh" review 2>&1 >/dev/null)"; rc=$?
check "K1 exit 3" 3 "$rc"; check "K1 one log line" 1 "$(nruns)"
check "K1 blocked:auth, station review, note has the real error" 1 "$(jq -s '[.[]|select(.result=="blocked:auth" and .station=="review" and (.note|startswith("gh failed: Failed to log in")))]|length' "$runs")"
check "K1 makes no worktree" "$wt" "$(nwt)"
case "$err$(cat "$runs")" in *ghp_SECRET123*) leak=yes ;; *) leak=no ;; esac; check "K1 leaks no token" no "$leak"
case "$err" in *"gh auth login -h github.com"*) ok=yes ;; *) ok=no ;; esac; check "K1 prints the command the owner must run" yes "$ok"
case "$err" in *"factory: error"*) noise=yes ;; *) noise=no ;; esac; check "K1 does not fire the ERR trap" no "$noise"

# K1 with a lease (a run dispatched by Nhịp): the stopped run releases its lease, so it never passes its TTL and calls the Medic.
st="$tmp/repo/.git/factory"; mkdir -p "$st/nhip"; echo '{"at":1700000000,"slot":1700000000,"automation_id":"a1","model":"sonnet"}' >"$st/nhip/review.lease"
GH_FAIL=1 "$bin/bot-workspace.sh" reviewer review:1700000000 >/dev/null 2>&1; rc=$?
check "K1 with a lease: exit 3, lease released" "3 no" "$rc $([ -e "$st/nhip/review.lease" ] && echo yes || echo no)"

# K2: git cannot reach origin → blocked:remote, a git note.
git -C "$tmp/repo" remote set-url origin "$tmp/missing.git"; : >"$runs"
err="$(GH_FAIL=1 "$bin/bot-workspace.sh" qa 2>&1 >/dev/null)"; rc=$?
check "K2 exit 3" 3 "$rc"; check "K2 one blocked:remote line (git is checked before gh)" 1 "$(jq -s '[.[]|select(.result=="blocked:remote" and (.note|startswith("git failed: fatal:")))]|length' "$runs")"
case "$err" in *"gh auth login"*) ok=no ;; *keychain*) ok=yes ;; *) ok=no ;; esac; check "K2 says check the network/keychain, not gh auth login" yes "$ok"
check "K2 makes no more worktrees" "$wt" "$(nwt)"

# K2 with a lease, real ledger: origin is unreachable, so the launcher could not run lease.sh; the lease is released all the same.
echo '{"at":1700000000,"slot":1700000000,"automation_id":"a1","model":"sonnet","started":"2023-11-14T22:13:20Z"}' >"$st/nhip/qa.lease"
GH_FAIL=1 "$bin/bot-workspace.sh" qa qa:1700000000 >/dev/null 2>&1; rc=$?
check "K2 with a lease: exit 3, lease released" "3 no" "$rc $([ -e "$st/nhip/qa.lease" ] && echo yes || echo no)"
# The same with an origin that hangs instead of refusing (#253): the run ends at the 20 second limit, never waits in the ledger
# (the lease is marked started only after the check), logs one blocked:remote line and releases its lease.
tcmd="$(command -v timeout || command -v gtimeout || true)"
if [ -n "$tcmd" ]; then
	git -C "$tmp/repo" config protocol.ext.allow always; git -C "$tmp/repo" remote set-url origin "ext::sleep 300"; : >"$runs"
	echo '{"at":1700000000,"slot":1700000000,"automation_id":"a1","model":"sonnet"}' >"$st/nhip/qa.lease"
	t0=$SECONDS; env -u AUTH_TIMEOUT_CMD "$bin/bot-workspace.sh" qa qa:1700000000 >/dev/null 2>&1; rc=$?; took=$((SECONDS - t0))
	check "hanging origin: exit 3, one blocked:remote line, lease released" "3 1 no" "$rc $(jq -s '[.[]|select(.result=="blocked:remote")]|length' "$runs") $([ -e "$st/nhip/qa.lease" ] && echo yes || echo no)"
	check "hanging origin: ends at the time limit (under 40 s)" yes "$([ "$took" -lt 40 ] && echo yes || echo "no, ${took}s")"
	git -C "$tmp/repo" remote set-url origin "$tmp/missing.git"
else echo "skip hanging origin: no timeout command on this machine (the check then has no time limit)"; fi
# The outage is reported (the Medic's mark and time), as in K4 below.
touch "$st/auth-reported"; date -u +%Y-%m-%dT%H:%M:%SZ >"$st/medic-last"; sleep 1
# K3 through Nhịp: origin is back; the next due slot of that station is dispatched, and no lease-ttl is left to call the Medic later.
git -C "$tmp/repo" remote set-url origin "$tmp/origin.git"
printf '#!/bin/bash\ncase "$1 $2" in "automations create") echo "{\\"result\\":{\\"automation\\":{\\"id\\":\\"a2\\"}}}" ;; *) echo "{}" ;; esac\n' >"$tmp/orca"
printf '#!/bin/sh\nexit 0\n' >"$tmp/slot"; chmod +x "$tmp/orca" "$tmp/slot"
printf '#key\tbot\tname\tchain\teffort\tcron\tgrace\tprecheck\tsection\ttask\nqa\tBig Head\tQA\tsonnet:sonnet\thigh\t* * * * *\t10\t-\tqa\t-\n' >"$tmp/stations.tsv"
ORCA="$tmp/orca" SLOT="$tmp/slot" FACTORY_STATIONS="$tmp/stations.tsv" TICK_NOW=$((1700000000 + 121*60)) "$bin/tick.sh" >/dev/null 2>&1
check "K3 next slot after recovery: station dispatched, no lease-ttl" "1 0" "$(jq -s '[.[]|select(.station=="nhip" and .ref=="qa")]|"\([.[]|select(.result=="dispatched")]|length) \([.[]|select(.result|startswith("lease-"))]|length)"' -r "$runs")"
# #253 K3: the outage is reported and the stopped run left no lease to expire, so the Medic precheck asks for no run.
"$bin/has-medic.sh" >/dev/null 2>&1; check "#253 K3 after the stopped run and the tick: no Medic run for that lease" 1 "$?"
rm -f "$st/nhip/qa.lease"; : >"$runs"; git -C "$tmp/repo" remote set-url origin "$tmp/missing.git"
GH_FAIL=1 "$bin/bot-workspace.sh" qa >/dev/null 2>&1   # back to the outage for K4

# K4: the Medic is called once per outage; signed in again and then a new outage calls it again.
rm -f "$st/medic-last" "$st/auth-reported"
medic() { "$bin/has-medic.sh" >/dev/null 2>&1; echo $?; }
check "K4 a blocked:remote line → the Medic runs" 0 "$(medic)"
touch "$st/auth-reported"; date -u +%Y-%m-%dT%H:%M:%SZ >"$st/medic-last"; sleep 1   # the Medic has reported
check "K4 reported → does not run again" 1 "$(medic)"
"$bin/bot-workspace.sh" build >/dev/null 2>&1   # a later slot, another station is still stopped
check "K4 another station stopped too → still no Medic" 1 "$(medic)"
git -C "$tmp/repo" remote set-url origin "$tmp/origin.git"
out="$("$bin/bot-workspace.sh" review 2>/dev/null)"; rc=$?
check "K3 working again → the run goes on, the reported mark is removed" "0 no" "$rc $([ -e "$st/auth-reported" ] && echo yes || echo no)"
check "K4 outage over, no new failure → no Medic for the past outage" 1 "$(medic)"
"$bin/bot-workspace.sh" review >/dev/null 2>&1   # the next normal slot (no mark) breaks nothing
check "K4 a normal slot after that → still no Medic" 1 "$(medic)"
sleep 1   # the new failure must not share a second with auth-cleared
GH_FAIL=1 "$bin/bot-workspace.sh" review >/dev/null 2>&1
check "K4 a new outage → the Medic runs again" 0 "$(medic)"

# Fitness (#253): FACTORY_LEDGER_DIRECT=1 bypasses the ledger launcher. Outside tests it is set before a command at exactly one
# place in factory/bin, the lease release in bot-workspace.sh; comment lines that mention it do not count.
check "FACTORY_LEDGER_DIRECT=1 set at exactly one place in factory/bin" "bot-workspace.sh 1" "$(grep -n 'FACTORY_LEDGER_DIRECT=1' "$src"/bin/* | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#' | awk -F: '{n=split($1,a,"/"); f[a[n]]++} END{for(k in f) printf "%s %d ", k, f[k]}' | sed 's/ $//')"

# #246 part 2: the Medic's start time is written as its run starts, also when the sign-in check then stops it (exit 3); other stations write none.
rm -f "$st/medic-start"; "$bin/bot-workspace.sh" review >/dev/null 2>&1
check "#246 another station writes no medic-start" no "$([ -e "$st/medic-start" ] && echo yes || echo no)"
t0="$(date -u +%FT%TZ)"; GH_FAIL=1 "$bin/bot-workspace.sh" medic >/dev/null 2>&1; rc=$?
check "#246 a stopped Medic run still has its start time" "3 yes" "$rc $([[ "$(cat "$st/medic-start" 2>/dev/null)" > "$t0" || "$(cat "$st/medic-start" 2>/dev/null)" = "$t0" ]] && echo yes || echo no)"
# #246 review 1: a Medic run stopped by the sign-in check goes on to tell Monica, so its lease stays, marked started (the tick releases
# it when the run ends, lease-ended, never an incident); another station's lease is released as before (K1 above).
echo '{"at":1700000000,"slot":1700000000,"automation_id":"a1","model":"sonnet"}' >"$st/nhip/medic.lease"
GH_FAIL=1 "$bin/bot-workspace.sh" medic medic:1700000000 >/dev/null 2>&1; rc=$?
check "#246 a stopped Medic run keeps its lease, marked started" "3 yes" "$rc $(jq -r 'if .started then "yes" else "no" end' "$st/nhip/medic.lease" 2>/dev/null || echo gone)"
rm -f "$st/nhip/medic.lease"
# #246 review 3: access back before the Medic reported (only the tick's nhip/outage mark): recovery is recorded all the same.
rm -f "$st/auth-reported" "$st/auth-cleared"; echo 2026-12-08T10:21:00Z >"$st/nhip/outage"
"$bin/bot-workspace.sh" review >/dev/null 2>&1
check "#246 access back with an unreported outage: auth-cleared written, mark gone" "yes no" "$([ -s "$st/auth-cleared" ] && echo yes || echo no) $([ -e "$st/nhip/outage" ] && echo yes || echo no)"

[ "$fails" -eq 0 ] && echo "ALL OK" || { echo "$fails failed"; exit 1; }

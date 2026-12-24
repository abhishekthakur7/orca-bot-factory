#!/usr/bin/env bash
# Tests nhip.sh (#255): Nhịp's launcher moves <checkout>-wt/factory-live to origin/main and runs that tick.sh, never touching
# the owner's checkout. A temp origin whose tick.sh is a probe saying which version ran. No real automations.
# Run when nhip.sh, tick.sh or bot-cleanup.sh change: bash factory/tests/nhip-launch-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT # only after the check above: a failed mktemp must never make this delete the caller's folder
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t FACTORY_LEDGER_DIRECT=1
gh() { echo "fake gh: $*" >&2; return 1; }; export -f gh
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
probe() { printf '#!/usr/bin/env bash\nprintf %%s "${NHIP_ERR:-}" >"%s/nhip-err"\necho "tick %s t0=${TICK_T0:-} args=$*"; exit 1\n' "$tmp" "$1"; } # exit 1: a normal tick; NHIP_ERR kept
push() { # version [file content-for-config.sh] → commit on origin/main, prints its sha
	probe "$1" >"$tmp/seed/factory/bin/tick.sh"; [ -z "${2:-}" ] || printf '%s\n' "$2" >"$tmp/seed/factory/config.sh"
	git -C "$tmp/seed" commit -qam "$1" && git -C "$tmp/seed" push -q origin HEAD:main && git -C "$tmp/seed" rev-parse HEAD
}
git init -q --bare -b main "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$tmp/seed" 2>/dev/null && cp -R "$src" "$tmp/seed/factory" || { echo "setup failed: git clone" >&2; exit 2; }
sed -i '' "s|^FACTORY_MAIN_CHECKOUT=.*|FACTORY_MAIN_CHECKOUT=\"$tmp/repo\"|" "$tmp/seed/factory/config.sh"
good_config="$(cat "$tmp/seed/factory/config.sh")"
git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm base && git -C "$tmp/seed" push -q origin HEAD:main
v1="$(push v1)"
git clone -q "$tmp/origin.git" "$tmp/repo" || { echo "setup failed: git clone" >&2; exit 2; }; R="$tmp/repo"; live="$R-wt/factory-live"; S="$R/.git/factory"
L="$S/bin/nhip.sh"
run() { "$L" "$@" 2>"$tmp/err"; }

bash "$R/factory/bin/nhip.sh" install; check "install: exits 0" 0 "$?"
check "install: launcher outside every worktree" yes "$([ -x "$L" ] && echo yes)"

# K1: first tick creates factory-live at origin/main and runs its tick.sh, passing args, exit code and TICK_T0.
t="$(date +%s)"; out="$(run --x)"; rc=$?
check "K1 first tick runs v1 with its exit code" "1 tick v1" "$rc ${out%% t0=*}"
t0="${out#*t0=}"; t0="${t0%% *}"; check "K1 TICK_T0 is when the launcher started" yes "$([ "$t0" -ge "$t" ] && [ "$t0" -le "$(date +%s)" ] && echo yes)"
check "K1 args reach tick.sh" "args=--x" "${out##* }"
check "K1 factory-live is a detached worktree at v1" "$v1 HEAD" "$(git -C "$live" rev-parse HEAD) $(git -C "$live" rev-parse --abbrev-ref HEAD)"

# K2, K3, K5: the owner's checkout is on a branch, ahead, dirty and has untracked files; a merge to main must not change a byte of it.
git -C "$R" switch -qc owner-work && echo local >>"$R/README.owner" && git -C "$R" add README.owner && git -C "$R" commit -qm local
echo edited >>"$R/factory/RUN.md"; echo staged >>"$R/factory/PLAYBOOK.md"; git -C "$R" add factory/PLAYBOOK.md
echo mine >"$R/notes.untracked"; mkdir -p "$R/scratch" && echo x >"$R/scratch/a"
snap() { # everything an owner could lose: refs, HEAD, index, stash, every file outside .git
	{ git -C "$R" for-each-ref --format='%(refname) %(objectname)' refs/heads; git -C "$R" symbolic-ref HEAD; git -C "$R" rev-parse HEAD
	  git -C "$R" ls-files -s; git -C "$R" stash list; git -C "$R" status --porcelain=v2
	  (cd "$R" && find . -path ./.git -prune -o -type f -print | sort | xargs shasum); } 2>&1
}
before="$(snap)"
v2="$(push v2)"
out="$(run)"; check "K1 next tick after a merge runs v2" "tick v2" "${out%% t0=*}"
check "K1 factory-live moved to v2" "$v2" "$(git -C "$live" rev-parse HEAD)"
check "K2/K3/K5 owner's checkout byte-identical" "$before" "$(snap)"
check "K2 owner's main not moved" "$v1" "$(git -C "$R" rev-parse refs/heads/main)"

# K4: origin refuses → the tick still runs, with the origin/main it has.
git -C "$R" remote set-url origin "$tmp/missing.git"
out="$(run)"; check "K4 origin unreachable: tick still runs" "1 tick v2" "$? ${out%% t0=*}"
# K4/R5: origin hangs → the network step is cut at its limit (2 s here) and the tick runs.
git -C "$R" remote set-url origin "ssh://hang.invalid/x.git"; git -C "$R" config core.sshCommand "sleep 30;"
s=$SECONDS; out="$(NHIP_NET_TIMEOUT=2 run)"; d=$((SECONDS - s))
check "K4 origin hangs: tick runs within the limit" "tick v2 fast" "${out%% t0=*} $([ "$d" -le 8 ] && echo fast || echo "slow ${d}s")"
# R5: no timeout command → no network at all (never unbounded), the tick runs.
s=$SECONDS; out="$(NHIP_TIMEOUT_CMD= run)"; d=$((SECONDS - s))
check "R5 no timeout command: skips the network" "tick v2 fast" "${out%% t0=*} $([ "$d" -le 3 ] && echo fast || echo "slow ${d}s")"
git -C "$R" config --unset core.sshCommand; git -C "$R" remote set-url origin "$tmp/origin.git"

# R3: a syntax error merged into config.sh and tick.sh still lets the next fix in.
push v3-bad 'FACTORY_REPO="unclosed' >/dev/null; printf 'if then\n' >"$tmp/seed/factory/bin/tick.sh"
git -C "$tmp/seed" commit -qam broken-tick && git -C "$tmp/seed" push -q origin HEAD:main
run >/dev/null; rc=$?; check "R3 a broken tick.sh is not an exit 1 (alarm)" yes "$([ "$rc" -ne 1 ] && echo yes)"
fix="$(push v4-fix "$good_config")"
out="$(run)"; check "R3 the fix after a broken merge runs" "tick v4-fix $fix" "${out%% t0=*} $(git -C "$live" rev-parse HEAD)"

# factory-live missing (deleted by hand): recreated.
rm -rf "$live"; out="$(run)"; check "factory-live recreated if missing" "tick v4-fix $fix" "${out%% t0=*} $(git -C "$live" rev-parse HEAD)"

# bot-cleanup.sh sweeps old bot-* worktrees and leaves factory-live alone.
git -C "$R" worktree add -q --detach "$R-wt/bot-old-1" origin/main
touch -t 202001010000 "$live" "$R-wt/bot-old-1"
(cd "$tmp" && FACTORY_CLEANUP_MAIN="$R" FACTORY_WT_MAX_AGE_HOURS=1 bash "$R/factory/bin/bot-cleanup.sh" >/dev/null 2>&1)
check "cleanup removes old bot-*, keeps factory-live" "gone kept" "$([ -d "$R-wt/bot-old-1" ] && echo kept || echo gone) $([ -f "$live/factory/bin/tick.sh" ] && echo kept || echo gone)"

# #275 K3: factory-live cannot move (a stale index.lock left by a killed git): the tick runs what is there and gets the reason
# (NHIP_ERR, tick.sh raises its hourly alarm with it); once the lock is gone, the next tick heals by itself.
lock="$(git -C "$live" rev-parse --absolute-git-dir)/index.lock"; touch "$lock"; v5="$(push v5)"
out="$(run)"; check "K3 stale index.lock: old tick runs, reason passed" "tick v4-fix yes" "${out%% t0=*} $(grep -q "could not move.*index.lock" "$tmp/nhip-err" && echo yes)"
rm -f "$lock"; out="$(run)"
check "K3 lock removed: next tick heals, no reason" "tick v5 $v5 none" "${out%% t0=*} $(git -C "$live" rev-parse HEAD) $([ -s "$tmp/nhip-err" ] && echo err || echo none)"
# K3: factory-live lost its .git file: it cannot be recreated in place; the reason is passed; removing the folder heals it.
rm -f "$live/.git"; v6="$(push v6)"
run >/dev/null; check "K3 lost .git: reason passed" yes "$(grep -q "could not create.*already exists" "$tmp/nhip-err" && echo yes)"
rm -rf "$live"; out="$(run)"; check "K3 broken folder removed: next tick heals" "tick v6 $v6" "${out%% t0=*} $(git -C "$live" rev-parse HEAD)"

# K5: the launcher is broken, a fix is on origin/main and this clone has not fetched it. The recovery line of RUN.md, run
# exactly as written from the root of a stale checkout, installs the fix. Three kinds of checkout: A last pulled before the
# launcher existed (no factory/bin/nhip.sh), B holding the broken launcher, C holding an older working copy (the owner's).
line="$(grep -o '`[^`]*nhip.sh[^`]*install[^`]*`' "$src/RUN.md" | head -1 | tr -d '`')"
git -C "$R" worktree add -q --detach "$tmp/ck-a" HEAD && git -C "$tmp/ck-a" rm -q factory/bin/nhip.sh && git -C "$tmp/ck-a" commit -qm no-launcher
git -C "$R" worktree add -q --detach "$tmp/ck-b" HEAD && printf 'if then\n' >"$tmp/ck-b/factory/bin/nhip.sh"
names=(A B C); dirs=("$tmp/ck-a" "$tmp/ck-b" "$R")
for i in 0 1 2; do
	printf '#!/usr/bin/env bash\nexit 3\n' >"$L"
	echo "# fix #275 ${names[$i]}" >>"$tmp/seed/factory/bin/nhip.sh"; git -C "$tmp/seed" commit -qam "nhip-fix ${names[$i]}" && git -C "$tmp/seed" push -q origin HEAD:main
	(cd "${dirs[$i]}" && eval "$line") >/dev/null 2>&1
	check "K5 recovery line from checkout ${names[$i]} installs the fixed launcher" "same" "$(git -C "$tmp/seed" show HEAD:factory/bin/nhip.sh | cmp -s - "$L" && echo same || echo "differs ($line)")"
done

# K4: a fix to bot-cleanup.sh is merged; the owner's checkout still has the old copy. RUN.md step 5, run exactly as written,
# runs the merged copy (through ledger.sh) and removes the run's worktree.
line="$(grep -o '`cd ~ && [^`]*bot-cleanup.sh[^`]*`' "$src/RUN.md" | head -1 | tr -d '`')"
sed -i '' "2i\\
touch \"$tmp/cleanup-merged\"
" "$tmp/seed/factory/bin/bot-cleanup.sh"
git -C "$tmp/seed" commit -qam cleanup-fix && git -C "$tmp/seed" push -q origin HEAD:main
bash "$R/factory/bin/ledger.sh" install
wt="$R-wt/bot-run-275"; git -C "$R" fetch -q origin && git -C "$R" worktree add -q --detach "$wt" origin/main
check "K4 the run's worktree exists before step 5" yes "$([ -d "$wt" ] && echo yes)"
line="${line//<STATE>/$S}"; line="${line//<this run\'s worktree>/$wt}"
(eval "$line") >/dev/null 2>&1
check "K4 step 5 runs the merged cleanup and removes the worktree" "merged gone" "$([ -f "$tmp/cleanup-merged" ] && echo merged || echo old) $([ -d "$wt" ] && echo kept || echo gone)"
check "K4 the owner's checkout copy is still the old one" no "$(grep -q cleanup-merged "$R/factory/bin/bot-cleanup.sh" && echo yes || echo no)"

# #317: a tick that cannot load (exit 2 or higher) is an alarm at most once an hour; a tick that loads resets the limit.
tickv() { # version exit-code → commit a tick.sh that exits with that code
	printf '#!/usr/bin/env bash\necho "tick %s"; exit %s\n' "$1" "$2" >"$tmp/seed/factory/bin/tick.sh"
	git -C "$tmp/seed" commit -qam "$1" && git -C "$tmp/seed" push -q origin HEAD:main
}
lrun() { TICK_NOW="$1" "$L" >/dev/null 2>&1; echo $?; }
t=2000000000; tickv broken 2
check "#317 K1 first failure to load: alarm (exit 2)" 2 "$(lrun $t)"
check "#317 K1 the same hour: no alarm turn (exit 1), one per tick" "1 1 1" "$(lrun $((t + 300))) $(lrun $((t + 1800))) $(lrun $((t + 3500)))"
check "#317 K1 held-back failures stay in error.log" 3 "$(grep -c 'alarm held back' "$S/nhip/error.log")"
check "#317 K1 after an hour: one more alarm" 2 "$(lrun $((t + 3600)))"
tickv fixed 1; check "#317 K2/K4 the tick loads again: its own code" 1 "$(lrun $((t + 3700)))"
tickv alarm 0; check "#317 K4 a tick's own alarm (exit 0) passes through" 0 "$(lrun $((t + 3750)))"
tickv broken-again 3; check "#317 K2 a new outage after a recovery alarms at once" 3 "$(lrun $((t + 3800)))"
# K3: the real tick.sh with a lib.sh that cannot be sourced: the limit still holds.
cp "$src/bin/tick.sh" "$tmp/seed/factory/bin/tick.sh"; printf 'if then\n' >>"$tmp/seed/factory/bin/lib.sh"
git -C "$tmp/seed" commit -qam broken-lib && git -C "$tmp/seed" push -q origin HEAD:main
check "#317 K3 broken lib.sh, an hour after the last alarm: alarm" yes "$(r=$(lrun $((t + 7500))); [ "$r" -ge 2 ] && echo yes || echo "no ($r)")"
check "#317 K3 broken lib.sh, five minutes later: no alarm turn" 1 "$(lrun $((t + 7800)))"

[ "$fails" -eq 0 ] && echo "nhip-launch-test: all ok" || { echo "nhip-launch-test: $fails failed"; exit 1; }

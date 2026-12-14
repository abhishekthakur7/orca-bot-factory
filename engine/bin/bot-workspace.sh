#!/usr/bin/env bash
# Bots run from their home (~/.orca/bots/<name>), not inside the repo. This script makes a clean worktree
# from origin/<base branch> for one run and prints its path. Usage: cd "$(<repo>/factory/bin/bot-workspace.sh <station> [<lease>])"
# <lease>: the "<key>:<number>" value from the prompt's "Lease: …" line when Nhịp dispatches the run (#118); the script marks the lease started.
. "$(dirname "$0")/lib.sh"
station="${1:?station}"
# The Medic's start time (#246 part 2), before anything that can stop the run (exit 3 below too): the Medic copies it to
# medic-last when done, so an incident logged while it ran is newer than the stamp and wakes the next Medic run.
[ "$station" != medic ] || now >"$STATE_DIR/medic-start"
# Clean old worktrees before the fetch (a full disk breaks the fetch too); a failed cleanup warns and goes on, it does not fail the run.
bash "$(dirname "$0")/bot-cleanup.sh" >&2 || {
	echo "factory: warning: bot-cleanup.sh failed, skipping" >&2
	echo "$(date -u +%FT%TZ) bot-workspace.sh: bot-cleanup.sh failed" >> "$STATE_DIR/logs/errors.log" 2>/dev/null || true
}

# Sign-in check before the heavy part (#128): gh and git use different credentials, and when one is broken the run
# only finds out at its last step (writing the verdict, pushing). Broken: exactly one runs.jsonl line, exit 3, no worktree.
# git first: offline, gh also reports "token is invalid", so a gh failure means a lost sign-in only when git reaches origin.
# The lease is marked started only after this check (#253): lease.sh start goes through the ledger launcher, whose read of
# origin has no time limit, so with an origin that hangs the run would never reach the check. The failure path makes only the two time-limited calls.
# Never reads, prints or stores a token; only the error line is kept (token-like strings masked). `trap - ERR`: a failure here is a result, not a script error.
t="${AUTH_TIMEOUT_CMD-$(command -v timeout || command -v gtimeout || true)}"   # AUTH_TIMEOUT_CMD= (empty) turns the time limit off; the test uses it
lease="${2:-}"
auth_fail() { # result side what-the-owner-must-do error exit-code
	local line; line="$(access_line "$4" "${5:-}")"
	log_run "$station" auth "$1" 0 "$2 failed: ${line:-no message}"
	# No run follows, so release the lease here, in both cases (blocked:remote and blocked:auth, #253): left in place it would hold
	# the station's next slots until its TTL, then call the Medic once per stopped run. FACTORY_LEDGER_DIRECT, the one production use
	# (bot-workspace-test.sh checks it stays the only one): the ledger launcher reads origin first, the very thing that may be
	# unreachable, and `lease.sh done|start` only touches this run's own lease file, the same in every version, so the newest rules add nothing.
	# The Medic's run goes on to tell Monica (PLAYBOOK §Medic): its lease is marked started instead, so no second Medic is sent while it
	# reports, and the tick releases it when the run ends (lease-ended); a run that died before reporting is then followed by a new one (#246).
	local lc=done; [ "$station" != medic ] || lc=start
	[ -z "$lease" ] || FACTORY_LEDGER_DIRECT=1 "$(dirname "$0")/lease.sh" "$lc" "$lease" >&2 || echo "factory: warning: could not $lc lease $lease" >&2
	echo "GitHub cannot be used ($2): the owner must $3. Error: ${line:-no message}. No worktree was made: stop this run now and report this line (station medic: still tell Monica, $FACTORY_MAIN_CHECKOUT/factory/PLAYBOOK.md §Medic)." >&2
	exit 3
}
err="$(trap - ERR; GIT_TERMINAL_PROMPT=0 ${t:+$t 20} git -C "$FACTORY_MAIN_CHECKOUT" ls-remote -q origin HEAD 2>&1 >/dev/null)" ||
	auth_fail blocked:remote git "check the network and unlock the machine/keychain (git uses osxkeychain)" "$err" $?
err="$(trap - ERR; ${t:+$t 20} gh auth status -h github.com 2>&1 >/dev/null)" ||
	auth_fail blocked:auth gh "run \`gh auth login -h github.com\`" "$err" $?
# Working again: write when the outage ended, then remove the mark. has-medic.sh counts only blocked:auth|remote lines newer
# than this time, so the lines of the outage just past never call the Medic again, and the next outage is reported again.
# The tick's mark of an outage not reported yet (nhip/outage) counts too (#246): a Medic run queued during the outage that starts
# after it ended finds those lines already over, and does not ask the owner to sign in.
if [ -e "$STATE_DIR/auth-reported" ] || [ -e "$STATE_DIR/nhip/outage" ]; then
	date -u +%Y-%m-%dT%H:%M:%SZ > "$STATE_DIR/auth-cleared"
	rm -f "$STATE_DIR/auth-reported" "$STATE_DIR/nhip/outage"
fi
[ -z "$lease" ] || "$(dirname "$0")/lease.sh" start "$lease" >&2 || echo "factory: warning: could not mark lease $lease started" >&2

git -C "$FACTORY_MAIN_CHECKOUT" fetch -q origin
# The date stays first (people read it); the PID and a random number make the name unique when two runs of a station start in the same second (#164).
dir="${FACTORY_MAIN_CHECKOUT}-wt/bot-${station}-$(date +%Y%m%dT%H%M%S)-$$-$RANDOM"
git -C "$FACTORY_MAIN_CHECKOUT" worktree add -q --detach "$dir" "origin/$FACTORY_BASE" >&2
# The run's lease, in the worktree's own git folder (gone with the worktree): once that lease is done or expired, disk-sweep.sh
# removes the worktree at the next tick when it is clean, pushed and idle, even if the run skipped RUN.md step 5 (#426).
[ -z "$lease" ] || echo "$lease" >"$(git -C "$dir" rev-parse --absolute-git-dir)/factory-lease"
# Optional shared build pool (config.sh FACTORY_SHARED_TARGET, e.g. "target" for Rust): the worktree's <name> is a symlink to a
# free slot of the factory's one pool (build-slot.sh), so a run reuses an earlier build and a removed worktree leaves nothing big
# behind. One pick at a time for the whole factory: lockf drops the lock when the process dies; -k keeps the file so waiters
# share one inode (as claim.sh). The project's .gitignore must list `/<name>` (no trailing /).
if [ -n "${FACTORY_SHARED_TARGET:-}" ]; then
	targets="${FACTORY_MAIN_CHECKOUT}-wt/.targets"
	mkdir -p "$targets"
	/usr/bin/lockf -k -t 600 "$targets/.pool.lock" bash "$(dirname "$0")/build-slot.sh" "$dir" >&2 ||
		echo "factory: warning: no build slot for $dir (it builds in the worktree's own $FACTORY_SHARED_TARGET/)" >&2
fi
echo "$dir"

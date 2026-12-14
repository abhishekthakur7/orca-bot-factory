#!/usr/bin/env bash
# Nhịp's launcher (#255): the precheck of "<project> · Nhịp" runs this, never tick.sh from the owner's checkout, which nothing
# updates (merged factory fixes did not run). It moves the factory's own detached worktree <checkout>-wt/factory-live to
# origin/main, then execs factory-live's tick.sh, so every tick (and the RUN.md, bot-workspace.sh, brief.sh and prechecks
# it hands to runs) is the merged version. The owner's checkout is never written.
# Installed as $STATE/bin/nhip.sh, outside every worktree, and sources nothing from the tree it moves: a bad merge to
# lib.sh, config.sh or tick.sh cannot stop the next fix from being pulled. Only git and bash.
#   $STATE/bin/nhip.sh [tick.sh args]   move factory-live, then run its tick.sh (TICK_T0 = when this started, for its budget)
#   nhip.sh install                    (re)install $STATE/bin/nhip.sh from origin/main's copy (setup-bots.sh and brief.sh)
# origin unreachable or slow: the tick runs with what is there. Tests: factory/tests/nhip-launch-test.sh
# (NHIP_NET_TIMEOUT=<seconds>, NHIP_TIMEOUT_CMD=<path or empty for none>).
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" GIT_TERMINAL_PROMPT=0
T0="$(date +%s)"
base="${FACTORY_BASE:-main}"
common="$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)" || { echo "factory: nhip: not inside a git repository: $0" >&2; exit 2; }
main="$(dirname "$common")"; live="$main-wt/factory-live"
git_() { git -C "$main" "$@"; }

if [ "${1:-}" = install ]; then
	bin="$common/factory/bin"; mkdir -p "$bin"; tmp="$bin/.nhip.$$"
	git_ show "origin/$base:factory/bin/nhip.sh" >"$tmp" 2>/dev/null || { rm -f "$tmp"; echo "factory: nhip: origin/$base has no factory/bin/nhip.sh" >&2; exit 1; }
	chmod +x "$tmp"
	if cmp -s "$tmp" "$bin/nhip.sh"; then rm -f "$tmp"; else mv "$tmp" "$bin/nhip.sh"; fi # rename: a running copy keeps its file
	exit 0
fi

# A reason also goes to the tick as NHIP_ERR: tick.sh raises its hourly alarm with it (#275), so a factory-live that cannot move
# is not a quiet "running behind". The next tick tries again, so it heals once the cause is gone.
NHIP_ERR=""
err() { NHIP_ERR="$*"; mkdir -p "$common/factory/nhip" && echo "$(date -u +%FT%TZ) nhip.sh: $*" >>"$common/factory/nhip/error.log"; }
# 1. The newest origin/main, only with a time limit (never unbounded: the precheck has 120 s). ls-remote takes no lock;
#    fetch only when that commit is not here yet (parallel fetches collide). Any failure: use the local origin/main.
to="${NHIP_TIMEOUT_CMD-$(command -v timeout || command -v gtimeout || true)}"; lim="${NHIP_NET_TIMEOUT:-15}"
target="" sha=""
if [ -n "$to" ]; then
	sha="$("$to" "$lim" git -C "$main" ls-remote origin "refs/heads/$base" 2>/dev/null | cut -f1)"
	if [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then
		git_ cat-file -e "$sha^{commit}" 2>/dev/null || "$to" "$lim" git -C "$main" fetch -q origin "$base" 2>/dev/null
		git_ cat-file -e "$sha^{commit}" 2>/dev/null && target="$sha"
	fi
fi
[ -n "$target" ] || target="$(git_ rev-parse -q --verify "refs/remotes/origin/$base^{commit}")" || target=""
# 2. factory-live: created if missing, forced to target (no person or run edits it).
if [ -n "$target" ]; then
	if ! git -C "$live" rev-parse -q --verify HEAD >/dev/null 2>&1; then
		git_ worktree prune 2>/dev/null
		out="$(git_ worktree add -q --detach "$live" "$target" 2>&1)" || err "could not create $live at $target: $(head -1 <<<"$out")"
	elif [ "$(git -C "$live" rev-parse HEAD)" != "$target" ]; then
		out="$(git -C "$live" checkout -q -f --detach "$target" 2>&1)" || err "could not move $live to $target, running what is there: $(head -1 <<<"$out")"
	fi
else err "no origin/$base to run; running what is there"; fi
# 3. This tick runs factory-live's tick.sh.
# A tick that cannot load (exit 2 or higher: config.sh, lib.sh or tick.sh broken, no tick.sh) is an alarm at most once an hour
# (#317): the limit lives here, not in lib.sh, so it holds while the factory's own files are what is broken. A held-back failure
# exits 1 (no model run) and leaves its line in error.log for the next alarm. A tick that loads (0 or 1) clears the stamp, so the
# next outage alarms at once.
done_() {
	local rc="$1" stamp="$common/factory/nhip/load-alarm-last" now last
	if [ "$rc" -le 1 ]; then rm -f "$stamp"; exit "$rc"; fi
	now="${TICK_NOW:-$(date +%s)}"; last="$(cat "$stamp" 2>/dev/null)"
	case "$last" in '' | *[!0-9]*) last=0 ;; esac
	if [ $((now - last)) -lt 3600 ]; then
		echo "$(date -u +%FT%TZ) nhip.sh: tick could not load (code $rc), alarm held back: one was sent at $(date -u -r "$last" +%FT%TZ)" >>"$common/factory/nhip/error.log"
		exit 1
	fi
	mkdir -p "$common/factory/nhip" && echo "$now" >"$stamp"; exit "$rc"
}
[ -f "$live/factory/bin/tick.sh" ] || { err "no $live/factory/bin/tick.sh"; done_ 2; }
rc=0; TICK_T0="$T0" NHIP_ERR="$NHIP_ERR" bash "$live/factory/bin/tick.sh" "$@" || rc=$?
done_ "$rc"

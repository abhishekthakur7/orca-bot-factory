#!/usr/bin/env bash
# Engine library for every factory script (any line). Scripts keep the books; agents do the thinking.
# A line adds its own helpers in factory/bin/lib-line.sh, sourced at the end.
set -Eeuo pipefail
# Orca runs bots with a minimal PATH: add Homebrew to get gh.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
trap 'rc=$?; msg="factory: error $rc at ${BASH_SOURCE[0]##*/}:$LINENO: $BASH_COMMAND"; echo "$msg" >&2; echo "$(date -u +%FT%TZ) $msg" >> "${STATE_DIR:-/tmp}/logs/errors.log" 2>/dev/null' ERR
command -v gh >/dev/null || { echo "factory: gh not found" >&2; exit 1; }
FACTORY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# FACTORY_REPO_ROOT: set by a line's launcher (the dev line's ledger.sh) when it runs a script from a snapshot of origin/<base>,
# so the caller's worktree stays the root.
REPO_ROOT="${FACTORY_REPO_ROOT:-$(cd "$FACTORY_DIR/.." && pwd -P)}"
# shellcheck source=/dev/null
. "$FACTORY_DIR/config.sh"
COMMON_DIR="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)"
STATE_DIR="$COMMON_DIR/factory"
mkdir -p "$STATE_DIR/logs"
# project.env lives in the shared state dir inside .git, where no branch, worktree or checkout can place it: a branch must not
# override config.sh (#195, #225). An older install kept it untracked in the main checkout: moved here once. One a branch
# committed there is never read.
old_env="$(dirname "$COMMON_DIR")/factory/project.env"
if [ ! -f "$STATE_DIR/project.env" ] && [ -f "$old_env" ]; then
	if git -C "$(dirname "$COMMON_DIR")" ls-files --error-unmatch factory/project.env >/dev/null 2>&1; then
		echo "factory: warning: ignoring $old_env (committed on the main checkout's branch); project settings are read from $STATE_DIR/project.env only (#225)" >&2
	else
		mv "$old_env" "$STATE_DIR/project.env" && echo "factory: moved $old_env to $STATE_DIR/project.env (#225)" >&2
	fi
fi
# shellcheck source=/dev/null
[ -f "$STATE_DIR/project.env" ] && . "$STATE_DIR/project.env"
RUNS="$STATE_DIR/runs.jsonl"
# The line's stages (config.sh sets FACTORY_STAGES); each is a factory:<stage> label.
STAGES="${FACTORY_STAGES:-idea ready building review approved needs-human}"

die() { echo "factory: $*" >&2; exit 1; }
# Digest issue: the saved number (FACTORY_DIGEST_ISSUE in project.env) if that issue is still open, else the lowest open issue labeled
# factory:digest. Reads REST (consistent at once), not Search, which can lag a few seconds after an issue is created. Prints the number, empty if none; fails if gh fails.
digest_issue() {
	local n="${FACTORY_DIGEST_ISSUE:-}"
	if [ -n "$n" ] && [ "$(gh api "repos/$FACTORY_REPO/issues/$n" --jq .state 2>/dev/null)" = open ]; then echo "$n"; return 0; fi
	gh api "repos/$FACTORY_REPO/issues?state=open&labels=factory:digest&per_page=100" --jq '[.[]|select(.pull_request|not)|.number]|min // empty'
}
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
access_line() { # error-output exit-code: the one line kept from a failed git/gh access check (#128, #246), token-like strings masked
	local line; line="$( { grep -m1 -E '^ *X ' <<<"$1" || grep -m1 . <<<"$1" || true; } | sed -E 's/^ *X //; s/(gh[opsu]_|github_pat_)[A-Za-z0-9_]+/***/g' | cut -c1-200)"
	[ -n "$line" ] || [ "${2:-}" != 124 ] || line="no answer within 20 seconds"   # timeout exits 124 with an empty stderr
	echo "${line:-no message}"
}

# Change the stage label: remove every other factory:<stage>, then add the new one.
# Labels go through the REST API (issues and PRs share the endpoint). Not `gh pr edit`: gh 2.63 still reads
# Projects (classic), which GitHub removed, so that command always fails.
label_add() { # number label...
	local num="$1" l args=(); shift
	for l in "$@"; do args+=(-f "labels[]=$l"); done
	gh api -X POST "repos/$FACTORY_REPO/issues/$num/labels" "${args[@]}" >/dev/null
}
label_rm() { # number label...  (missing labels are skipped; a read or delete error fails)
	# Explicit `|| return`: when the function is called after `||` or inside `if`, set -e has no effect inside it.
	local num="$1" l cur; shift
	cur="$(gh api "repos/$FACTORY_REPO/issues/$num/labels" --jq '.[].name')" || return 1
	for l in "$@"; do
		grep -qxF "$l" <<<"$cur" || continue
		gh api -X DELETE "repos/$FACTORY_REPO/issues/$num/labels/$(jq -rn --arg l "$l" '$l|@uri')" >/dev/null || return 1
	done
}
set_stage() { # kind(issue|pr) number stage
	local kind="$1" num="$2" stage="$3" rm=() s
	for s in $STAGES; do [ "$s" = "$stage" ] || rm+=("factory:$s"); done
	# Labels the line clears when a PR leaves needs-human (config.sh FACTORY_PR_CLEAR_OFF_NEEDS_HUMAN, space separated).
	[ "$kind" = pr ] && [ "$stage" != needs-human ] && for s in ${FACTORY_PR_CLEAR_OFF_NEEDS_HUMAN:-}; do rm+=("$s"); done
	# Explicit `|| return`: called after `||`, set -e is off here and a failed add would still drop the old stage (#268).
	label_add "$num" "factory:$stage" || return 1
	label_rm "$num" "${rm[@]}" || return 1
	[ "$kind" = issue ] && project_sync "$num" "$stage" || true
}

# Sync the GitHub Project Status column from labels (no GitHub Actions).
project_sync() { # issue stage
	[ -n "${FACTORY_PROJECT_ID:-}" ] || return 0
	local opt_var item
	opt_var="FACTORY_OPT_$(echo "$2" | tr 'a-z-' 'A-Z_')"
	[ -n "${!opt_var:-}" ] || return 0
	item="$(gh project item-add "$FACTORY_PROJECT_NUMBER" --owner "$FACTORY_OWNER" \
		--url "https://github.com/$FACTORY_REPO/issues/$1" --format json --jq .id 2>/dev/null)" || return 0
	gh project item-edit --id "$item" --project-id "$FACTORY_PROJECT_ID" \
		--field-id "$FACTORY_STATUS_FIELD_ID" --single-select-option-id "${!opt_var}" >/dev/null 2>&1 || true
}

# The shared words of the bot run log standard (factory/spec/bot-run-log-v1.schema.json, from the Bot Metrics repo)
# for a station and its result (this table names the dev line's stations; a line with other names redefines
# run_words in its lib-line.sh): prints "role outcome place", place "-" when the line does not move a pr#/issue# task.
run_words() { # station result ref
	local st="$1" r="${2%%:*}" ref="$3" role outcome place=-
	case "$st" in
	stage) role=board ;; builder*) role=build ;; gate) role=gate ;; review|reviewer) role=review ;;
	qa|qa-mouse) role=qa ;; shipper|publish) role=ship ;; nhip) role=schedule ;;
	navigator|architect|designer) role=plan ;; *) role=ops ;;
	esac
	case "$r" in
	claimed|claimed-rework) outcome=claimed ;; noship) outcome=changes ;; fail|deps-error) outcome=failed ;;
	skipped-deps|wip-full|lease-*|skip-grace|skip-limited|skip-budget|wait-slot) outcome=skipped ;; yielded) outcome=released ;; escalated) outcome=handed-off ;;
	needs-mouse|stuck) outcome=needs-human ;;
	opened|moved|pass|changes|failed|blocked|merged|dispatched|skipped|stale|released|dropped|handed-off|needs-human) outcome="$r" ;;
	*) outcome=info ;;
	esac
	[ "$role" != board ] || { [ "$r" = needs-human ] && outcome=needs-human || outcome=moved; }
	if [[ "$ref" =~ ^(pr|issue)#[0-9]+$ ]]; then
		if [ "$outcome" = needs-human ]; then place=human
		else case "$role" in
			board) case "$r" in idea|design|arch) place=plan ;; ready) place=ready ;; building|rework) place=build ;;
				review) place=review ;; qa) place=qa ;; approved) place=ship ;; esac ;;
			review) case "$outcome" in pass) place=qa ;; changes) place=build ;; *) place=review ;; esac ;;
			qa) case "$outcome" in pass) place=ship ;; changes) place=build ;; dropped|released) ;; *) place=qa ;; esac ;;
			ship) [ "$outcome" = merged ] && place=done || place=ship ;;
			gate) place=build ;;
			build) case "$outcome" in opened) place=review ;; released) [ "${ref%%#*}" = issue ] && place=ready || place=build ;; *) place=build ;; esac ;;
		esac; fi
	fi
	echo "$role $outcome $place"
}

log_run() { # station ref result [rounds] [note]
	# One line of the bot run log standard, version 1 (factory/spec/). ws: the current run's worktree (bot-<station>-<time>),
	# so the Bot Metrics plugin can tie the run's tokens to the right PR/issue.
	local ws role outcome place; ws="$(basename "$REPO_ROOT")"; case "$ws" in bot-*) ;; *) ws="" ;; esac
	read -r role outcome place <<<"$(run_words "$1" "$3" "$2")"
	jq -cn --arg t "$(now)" --arg s "$1" --arg r "$2" --arg o "$3" --arg n "${4:-0}" --arg m "${5:-}" --arg w "$ws" \
		--arg ro "$role" --arg oc "$outcome" --arg pl "$place" \
		'{schema:"bot-run-log/1",time:$t,station:$s,ref:$r,result:$o,role:$ro,outcome:$oc} + (if $pl == "-" then {} else {place:$pl} end)
		+ {rounds:($n|tonumber? // 0),note:$m} + (if $w == "" then {} else {ws:$w} end)' >> "$RUNS"
}

# The line's own helpers (PRs, lanes, dependencies...).
# shellcheck source=/dev/null
[ ! -f "$FACTORY_DIR/bin/lib-line.sh" ] || . "$FACTORY_DIR/bin/lib-line.sh"

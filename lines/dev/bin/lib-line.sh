#!/usr/bin/env bash
# Helpers of the dev line (issues → PRs → review → QA → ship), sourced by factory/bin/lib.sh. Not run on its own.
mkdir -p "$STATE_DIR/qa" "$STATE_DIR/digest"

# A bookkeeping script started from a worktree (a PR branch, a stale main checkout) runs as it is on the newest origin/main instead (#195).
# FACTORY_LEDGER_DIRECT runs the called copy: factory/tests, and one production call, bot-workspace.sh releasing the lease of a run
# its sign-in check stopped (#253); origin may be unreachable there, and `lease.sh done` only removes that run's own lease file.
case " verdict.sh stage.sh label.sh ship.sh claim.sh lease.sh still-mine.sh mouse.sh artifact.sh real-use-ready.sh menu.sh gate.sh open-pr.sh " in *" ${0##*/} "*)
	if [ -z "${FACTORY_LEDGER_SHA:-}" ] && [ -z "${FACTORY_LEDGER_DIRECT:-}" ]; then
		if [ -x "$STATE_DIR/bin/ledger.sh" ] || bash "$FACTORY_DIR/bin/ledger.sh" install; then
			[ ! -L "$STATE_DIR/bin/${0##*/}" ] || FACTORY_REPO_ROOT="$REPO_ROOT" exec "$STATE_DIR/bin/${0##*/}" "$@"
			# No link: origin/main's launcher does not list this script yet (a branch that adds one, #265). Run this copy, loudly.
			echo "factory: warning: origin/$FACTORY_BASE's launcher does not run ${0##*/} yet; running this copy" >&2
		elif git -C "$REPO_ROOT" cat-file -e "origin/$FACTORY_BASE:factory/bin/ledger.sh" 2>/dev/null; then
			echo "factory: could not install $STATE_DIR/bin/ledger.sh; ${0##*/} not run." >&2
			[ "${0##*/}" != still-mine.sh ] || exit 2 # 1 would read as "the PR left the stage" (RUN.md 3a)
			exit 1
		else
			# Only until #195 is on main (main has no launcher yet, so its own copies are the old ones): run this copy, loudly.
			echo "factory: warning: origin/$FACTORY_BASE has no factory/bin/ledger.sh yet; running this copy of ${0##*/}" >&2
		fi
	fi ;;
esac

swift_tool() { # name: prints the path of factory/bin/<name>.swift built once per version of its source (#208)
	local src="$FACTORY_DIR/bin/$1.swift" out
	out="$STATE_DIR/tools/$1-$(shasum "$src" | cut -c1-12)"
	[ -x "$out" ] && { echo "$out"; return 0; }
	mkdir -p "$STATE_DIR/tools"
	swiftc -O "$src" -o "$out.$$" >&2 && mv "$out.$$" "$out" && echo "$out" || { rm -f "$out.$$"; return 1; }
}

# A PR QA may use the real mouse on (jq on a PR with .labels): it has the owner's `qa:mouse-ok`, and the PR is at `factory:qa`
# or in `needs-human` with the `qa:needs-mouse` mark that QA itself wrote (only QA writes it, after review passed).
MOUSE_READY='(any(.labels[]; .name=="qa:mouse-ok") and (any(.labels[]; .name=="factory:qa") or (any(.labels[]; .name=="factory:needs-human") and any(.labels[]; .name=="qa:needs-mouse"))))'

# May QA keep a PR that is not at factory:qa? exit 0: yes (MOUSE_READY, or mouse.sh claim spent this PR's qa:mouse-ok and
# QA has not given its verdict yet, mark qa/mouse-used-<pr>, and the PR still waits in needs-human + qa:needs-mouse; the mark
# outlives mouse.sh release, so a run that gives the mouse back before its verdict keeps the PR); exit 1: no; exit 2: labels could not be read.
qa_may_keep() { # pr
	local labels
	labels="$(gh api "repos/$FACTORY_REPO/issues/$1/labels" --jq '{labels:[.[]|{name}]}' 2>/dev/null)" || return 2
	if jq -e "$MOUSE_READY" >/dev/null 2>&1 <<<"$labels"; then return 0; fi
	[ -f "$STATE_DIR/qa/mouse-used-$1" ] || return 1
	jq -e 'any(.labels[]; .name=="factory:needs-human") and any(.labels[]; .name=="qa:needs-mouse")' >/dev/null 2>&1 <<<"$labels" || return 1
}

# gh 2.63 has no closingIssuesReferences field in `pr view`, so ask GraphQL directly.
issue_of_pr() { gh api graphql -F o="${FACTORY_REPO%/*}" -F r="${FACTORY_REPO#*/}" -F n="$1" -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){closingIssuesReferences(first:1){nodes{number}}}}}' --jq '.data.repository.pullRequest.closingIssuesReferences.nodes[0].number // empty'; }
lane_of() { # kind num -> opus|sonnet
	gh "$1" view "$2" -R "$FACTORY_REPO" --json labels --jq '[.labels[].name|select(startswith("builder:"))][0] // "builder:opus" | sub("builder:";"")'
}
pr_stages() { # pr -> the PR's factory:* stages, comma separated (empty if none)
	gh api "repos/$FACTORY_REPO/issues/$1/labels" --jq '[.[].name|select(startswith("factory:"))|ltrimstr("factory:")]|join(",")'
}
# Protected paths (config.sh FACTORY_PROTECTED_PATHS): prints the PR's changed files, old and new names, under any of them.
# Exit 0: the PR touches none; 1: it touches one; 2: its file list could not be read or compared (callers treat 2 as protected:
# fail closed). A path is matched from the repository's root, as a prefix, as written in the list; an entry may also be a
# pattern (config/*.yml: *, ? and [..], where * also crosses folders). Three ways past the list are closed:
# - names are compared the way a Mac's disk compares them (letter case, look-alike and invisible characters ignored):
#   .Cursor/hooks.json is the same file as .cursor/hooks.json there;
# - a folder in the list also covers a file of that very name: a symlink named .cursor that points at another folder would
#   otherwise turn that folder into the protected one;
# - GitHub lists at most 3000 files of a PR: at that many, the rest cannot be seen, so the PR counts as unreadable (2).
protected_files() { # pr
	local files out
	files="$(gh api "repos/$FACTORY_REPO/pulls/$1/files" --paginate \
		--jq '.[] | "F\t" + .filename, (if .previous_filename then "P\t" + .previous_filename else empty end)' 2>/dev/null)" || return 2
	out="$(printf '%s\n' "$files" | python3 -I -c '
import sys, fnmatch, unicodedata
def fold(s): return "".join(c for c in unicodedata.normalize("NFKC", s).casefold() if unicodedata.category(c) != "Cf")
paths = [fold(p) for p in sys.argv[1].split()]
def hit(f):
    for p in paths:
        if f.startswith(p) or (p.endswith("/") and f == p[:-1]): return True
        if any(c in p for c in "*?[") and (fnmatch.fnmatchcase(f, p) or fnmatch.fnmatchcase(f, p + "*")): return True
    return False
count = 0
for line in sys.stdin.buffer.read().decode("utf-8", "replace").split("\n"):
    if line[:2] == "F\t": count += 1
    name = line[2:] if line[:2] in ("F\t", "P\t") else line  # no mark: the rest of a name that holds a line break
    if name and hit(fold(name)): sys.stdout.buffer.write(name.encode("utf-8", "replace") + b"\n")
sys.exit(3 if count >= 3000 else 0)
' "$FACTORY_PROTECTED_PATHS")" || return 2
	[ -n "$out" ] || return 0
	printf '%s\n' "$out"; return 1
}
head_status() { # sha -> success|failure|pending|none
	gh api "repos/$FACTORY_REPO/commits/$1/statuses" --jq "[.[]|select(.context==\"$FACTORY_STATUS_CONTEXT\")][0].state // \"none\""
}
deps_open() { # issue -> the open #N on the body's "Depends on" line (older issues: "Phụ thuộc") (one number per line; prints nothing if none)
	# If the body or a state cannot be read (network, 5xx, #N missing), report it and return 1: unverified never counts as closed.
	local body d st
	body="$(gh issue view "$1" -R "$FACTORY_REPO" --json body --jq .body)" || { echo "factory: could not read #$1 to check dependencies" >&2; return 1; }
	for d in $(printf '%s\n' "$body" | { grep -iE 'depends on|phụ thuộc|PHỤ THUỘC' || true; } | { grep -oE '#[0-9]+' || true; } | tr -d '#' | sort -un); do
		[ "$d" != "$1" ] || continue
		st="$(gh issue view "$d" -R "$FACTORY_REPO" --json state --jq .state)" || { echo "factory: could not read the state of #$d (dependency of #$1)" >&2; return 1; }
		case "$st" in CLOSED|MERGED) ;; *) echo "$d" ;; esac
	done
}
size_of() { # kind num -> chore|small|large, set at design by its size:* label; empty when it has none
	gh "$1" view "$2" -R "$FACTORY_REPO" --json labels --jq '[.labels[].name|select(test("^size:(chore|small|large)$"))][0] // "" | ltrimstr("size:")'
}
prs_in_flight() { # -> work in flight: open PRs at a factory stage that still needs work (approved waits only for the merge,
	# parked blocks nothing), plus builds with no PR yet (issues at factory:building with no open factory/<n>- PR).
	local prs b
	prs="$(gh pr list -R "$FACTORY_REPO" --state open --limit 200 --json labels,headRefName)"
	b="$(gh issue list -R "$FACTORY_REPO" --state open --label factory:building --limit 100 --json number --jq '.[].number')"
	jq -r --arg b "$b" '([.[]|select(any(.labels[].name; startswith("factory:") and . != "factory:approved" and . != "factory:parked"))]|length) as $n
		| [.[] | (.headRefName // "") | capture("^factory/(?<n>[0-9]+)-")? | .n] as $has
		| $n + ($b | split("\n") | map(select(length > 0 and (. as $x | $has | index($x) | not))) | length)' <<<"$prs"
}
ready_issues() { # lane -> the lane's ready issue numbers in claim order: goal rank of the milestone (FACTORY_GOAL_ORDER,
	# from the "G<n>" first word of its title; none or unranked last), then milestone due date (none last), then number.
	# Only approved designs (design:ok) with a size; the size picks the lane (chore/small -> sonnet, large -> opus). Epics and parked ideas never.
	# One milestone at a time (FACTORY_ONE_MILESTONE=1, off by default): only the current milestone's issues, for every lane. The current one is the
	# first, in the order above, that a bot can still move: an issue being built, checked or merged, or a ready one that waits for no
	# open issue. A milestone left with only parked, needs-human, undesigned or blocked work does not stop the line: the next one is
	# current until that work is ready again. `hotfix` issues then come first, whatever their milestone.
	local lane="$1" rows cur="" found="" n l st title waits
	case "$lane" in sonnet|opus) ;; *) return 0 ;; esac
	rows="$(gh issue list -R "$FACTORY_REPO" --state open --author "$FACTORY_OWNER" --limit 500 --json number,labels,milestone --jq . \
		| jq -r --arg order "${FACTORY_GOAL_ORDER:-G1 G2 G3 G4}" '
		def has($l): any(.labels[]; .name == $l);
		($order | split(" ")) as $o
		| [.[] | select((has("factory:epic") or has("factory:idea")) | not)
			| (if has("size:large") then "opus" elif has("size:chore") or has("size:small") then "sonnet" else "-" end) as $lane
			| (if has("factory:ready") then (if has("design:ok") and $lane != "-" then (if has("hotfix") then "hotfix" else "ready" end) else null end)
				elif any(.labels[].name; IN("factory:building", "factory:review", "factory:rework", "factory:qa", "factory:check", "factory:approved")) then "moving"
				else null end) as $st
			| select($st)
			| {n: .number, lane: $lane, st: $st, title: (.milestone.title // ""), due: (.milestone.dueOn // "9999")}]
		| sort_by([((.title | split(" ")[0]) as $g | ($o | index($g)) // 99), .due, .title, .n])[]
		| [.n, .lane, .st, .title] | @tsv')" || return 1
	[ -n "$rows" ] || return 0
	if [ "${FACTORY_ONE_MILESTONE:-0}" = 0 ]; then
		awk -F'\t' -v l="$lane" '$3 != "moving" && $2 == l { print $1 }' <<<"$rows"; return 0
	fi
	awk -F'\t' -v l="$lane" '$3 == "hotfix" && $2 == l { print $1 }' <<<"$rows"
	while IFS=$'\t' read -r n l st title; do
		# A dependency that cannot be read keeps the milestone current: a network error must not send the bots to the next one.
		if [ "$st" = moving ] || awk -F'\t' -v t="$title" '$3 == "moving" && $4 "" == t "" { f = 1 } END { exit !f }' <<<"$rows" \
			|| ! waits="$(deps_open "$n" </dev/null)" || [ -z "$waits" ]; then cur="$title"; found=1; break; fi
	done <<<"$rows"
	[ -n "$found" ] || return 0
	awk -F'\t' -v l="$lane" -v t="$cur" '$3 == "ready" && $2 == l && $4 "" == t "" { print $1 }' <<<"$rows"
}

# push_branch [<branch>] (#367): the ONLY way a factory script pushes a work branch. The destination is always named
# (<branch>:refs/heads/<branch>), so the push never depends on push.default; a branch cut from origin/main used to track
# main, and `git push -u origin <branch>` then wrote the commit straight to main. Refuses main and any branch that tracks main.
push_branch() {
	local b="${1:-$(git rev-parse --abbrev-ref HEAD)}" up
	{ [ -n "$b" ] && [ "$b" != HEAD ]; } || die "refusing to push: not on a branch"
	[ "$b" != "$FACTORY_BASE" ] || die "refusing to push $b: a factory step never pushes $FACTORY_BASE; only the ship step merges"
	up="$(git rev-parse --abbrev-ref --symbolic-full-name "$b@{upstream}" 2>/dev/null || true)"
	case "$up" in "$FACTORY_BASE"|*/"$FACTORY_BASE") die "refusing to push $b: it tracks $up. Fix: git branch --unset-upstream $b" ;; esac
	git push -q -u origin "$b:refs/heads/$b"
}

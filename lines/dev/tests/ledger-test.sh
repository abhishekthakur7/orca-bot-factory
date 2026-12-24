#!/usr/bin/env bash
# Tests ledger.sh (#195): bookkeeping scripts run as they are on the newest origin/main, whichever branch is checked out.
# A temp origin whose main has a probe verdict.sh; branches with their own verdict.sh must never be the one that runs.
# Run when ledger.sh or lib.sh changes: bash factory/tests/ledger-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT # only after the check above: a failed mktemp must never make this delete the caller's folder
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
gh() { echo "fake gh: $*" >&2; return 1; }; export -f gh
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
has() { case "$3" in *"$2"*) check "$1" yes yes ;; *) check "$1" "…$2…" "$3" ;; esac; }
probe() { # version → a verdict.sh that keeps the books through lib.sh and says which copy ran
	printf '#!/usr/bin/env bash\n. "$(dirname "$0")/lib.sh"\necho "%s sha=${FACTORY_LEDGER_SHA:-} root=$REPO_ROOT state=$STATE_DIR args=$* rounds=$FACTORY_MAX_ROUNDS"\n' "$1"
}
git init -q --bare -b main "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$tmp/seed" 2>/dev/null && cp -R "$src" "$tmp/seed/factory" && rm -f "$tmp/seed/factory/project.env"
probe main-v1 >"$tmp/seed/factory/bin/verdict.sh"
git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm v1 && git -C "$tmp/seed" push -q origin HEAD:main
v1="$(git -C "$tmp/seed" rev-parse HEAD)"
git clone -q "$tmp/origin.git" "$tmp/repo"; R="$tmp/repo"; S="$R/.git/factory"
# A branch cut before the fix: its verdict.sh does not even load lib.sh (like #107, cut before #140).
git -C "$R" switch -qc old && printf '#!/usr/bin/env bash\necho branch-old\n' >"$R/factory/bin/verdict.sh" && git -C "$R" commit -qam old
# A PR that edits verdict.sh to always pass, keeping lib.sh.
git -C "$R" switch -qc evil main && probe branch-evil >"$R/factory/bin/verdict.sh" && git -C "$R" commit -qam evil

bash "$R/factory/bin/ledger.sh" install; check "install: exits 0" 0 "$?"
check "install: launcher and links" "ledger.sh ledger.sh" "$(readlink "$S/bin/verdict.sh") $(readlink "$S/bin/lease.sh")"
check "install: mouse-loan links (#265)" "ledger.sh ledger.sh" "$(readlink "$S/bin/still-mine.sh") $(readlink "$S/bin/mouse.sh")"
check "install: artifact store link" "ledger.sh" "$(readlink "$S/bin/artifact.sh")"

# K1: on a branch cut before the fix, the launcher runs main's verdict.sh, with the caller's worktree as root and sha= set.
git -C "$R" switch -q old
out="$(cd "$R" && "$S/bin/verdict.sh" 7 qa pass 2>&1)"; check "K1 old branch: exits 0" 0 "$?"
has "K1 runs main's copy" "main-v1 sha=$v1 root=$R state=$S args=7 qa pass" "$out"

# K2: a PR that edits verdict.sh: neither the launcher nor the branch's own file runs the PR's copy.
git -C "$R" switch -q evil
out="$(cd "$R" && "$S/bin/verdict.sh" 7 qa pass 2>&1)"; has "K2 launcher runs main's copy" "main-v1 sha=$v1" "$out"
out="$(cd "$R" && factory/bin/verdict.sh 7 qa pass 2>&1)"; has "K2 the branch's own file is sent to main's copy" "main-v1 sha=$v1 root=$R" "$out"

# K2b: a PR (in a linked worktree, as review and QA runs use) commits factory/project.env: main's copy must not source it,
# so neither its code runs nor its FACTORY_MAX_ROUNDS overrides main's config.sh.
want="$(bash -c '. "$1"; echo "$FACTORY_MAX_ROUNDS"' _ "$src/config.sh")"
git -C "$R" worktree add -q -b envpr "$tmp/wt" origin/main
printf 'echo PROJECT-ENV-FROM-PR-RAN\nFACTORY_MAX_ROUNDS=99\n' >"$tmp/wt/factory/project.env"
git -C "$tmp/wt" add factory/project.env && git -C "$tmp/wt" commit -qm envpr
out="$(cd "$tmp/wt" && "$S/bin/verdict.sh" 7 review pass 2>&1)"; has "K2b runs main's copy from the worktree" "main-v1 sha=$v1 root=$tmp/wt state=$S" "$out"
case "$out" in *PROJECT-ENV-FROM-PR-RAN*) check "K2b the PR's project.env is not sourced" no yes ;; *) check "K2b the PR's project.env is not sourced" no no ;; esac
has "K2b round limit stays main's" "rounds=$want" "$out"
git -C "$R" worktree remove -f "$tmp/wt"

# #225 K1: the main checkout itself is on a branch that commits factory/project.env: no script sources it, from any worktree.
git -C "$R" switch -qc envmain main
printf 'echo PROJECT-ENV-FROM-MAIN-CHECKOUT-RAN\nFACTORY_MAX_ROUNDS=99\n' >"$R/factory/project.env"
git -C "$R" add factory/project.env && git -C "$R" commit -qm envmain
git -C "$R" worktree add -q --detach "$tmp/wt2" origin/main
out="$(cd "$tmp/wt2" && "$S/bin/verdict.sh" 7 review pass 2>&1)"
case "$out" in *PROJECT-ENV-FROM-MAIN-CHECKOUT-RAN*) check "#225 K1 the checkout's committed project.env is not sourced" no yes ;; *) check "#225 K1 the checkout's committed project.env is not sourced" no no ;; esac
has "#225 K1 round limit stays main's" "rounds=$want" "$out"
has "#225 K1 says why it is ignored" "ignoring $R/factory/project.env" "$out"
check "#225 K1 nothing copied to the state dir" no "$([ -e "$S/project.env" ] && echo yes || echo no)"
# #225 K3: an existing install with an untracked project.env in the main checkout: moved once to the state dir, still read.
git -C "$R" switch -q evil
printf 'FACTORY_MAX_ROUNDS=5\n' >"$R/factory/project.env"
out="$(cd "$tmp/wt2" && "$S/bin/verdict.sh" 7 review pass 2>&1)"
has "#225 K3 the old file's settings still apply" "rounds=5" "$out"
has "#225 K3 says it moved" "moved $R/factory/project.env to $S/project.env" "$out"
check "#225 K3 moved, not copied" "no yes" "$([ -e "$R/factory/project.env" ] && echo yes || echo no) $([ -e "$S/project.env" ] && echo yes || echo no)"
out="$(cd "$tmp/wt2" && "$S/bin/verdict.sh" 7 review pass 2>&1)"; has "#225 K3 read from the state dir next time" "rounds=5" "$out"
rm -f "$S/project.env"; git -C "$R" worktree remove -f "$tmp/wt2"

# K3: origin/main moved on and the local refs are stale: the newest origin/main runs.
probe main-v2 >"$tmp/seed/factory/bin/verdict.sh"
git -C "$tmp/seed" commit -qam v2 && git -C "$tmp/seed" push -q origin HEAD:main; v2="$(git -C "$tmp/seed" rev-parse HEAD)"
check "K3 local origin/main is stale" "$v1" "$(git -C "$R" rev-parse origin/main)"
out="$(cd "$R" && "$S/bin/verdict.sh" 7 2>&1)"; has "K3 runs the newest origin/main" "main-v2 sha=$v2" "$out"
# Called from outside the repo (RUN.md step 5 runs lease.sh after cd ~): the main checkout is the root.
out="$(cd "$tmp" && "$S/bin/verdict.sh" 7 2>&1)"; has "outside the repo: main checkout as root" "main-v2 sha=$v2 root=$R " "$out"
# origin cannot be read: a clear error, nothing runs, no fallback to the snapshot already on disk.
git -C "$R" remote set-url origin "$tmp/missing.git"
out="$(cd "$R" && "$S/bin/verdict.sh" 7 2>&1)"; check "K3 origin unreachable: exits 1" 1 "$?"
has "K3 says why" "could not read origin/main" "$out"
case "$out" in *main-v*) check "K3 no older copy ran" no yes ;; *) check "K3 no older copy ran" no no ;; esac
# still-mine.sh: exit 1 means "the PR left the stage, stop silently" (RUN.md 3a), so a launcher failure must be 2 (#265 review).
out="$(cd "$R" && "$S/bin/still-mine.sh" 7 qa qa 2>&1)"; check "origin unreachable: still-mine exits 2" 2 "$?"
check "origin unreachable: still-mine logs no stale line" 0 "$(cat "$S/runs.jsonl" 2>/dev/null | grep -c '"stale"')"
git -C "$R" remote set-url origin "$tmp/origin.git"

# K1 with the real verdict.sh: main's copy writes the PR's HEAD as sha= into both the verdict comment and the runs.jsonl row.
# The fake gh keeps PR #7 at factory:qa with no comments, records the comment body, and accepts label edits.
cp "$src/bin/verdict.sh" "$tmp/seed/factory/bin/verdict.sh" && git -C "$tmp/seed" commit -qam real && git -C "$tmp/seed" push -q origin HEAD:main
git -C "$R" switch -q old; export PR_HEAD="$(git -C "$R" rev-parse HEAD)" COMMENT="$tmp/comment"
fake_gh() { local q="" a prev=""; for a in "$@"; do [ "$prev" = --jq ] && q="$a"; prev="$a"; done
	case "$*" in
	"api -X "*|"api graphql"*) ;;
	"api "*labels*) echo '[{"name":"factory:qa"}]' | jq -r "$q" ;;
	"pr view"*headRefOid*) echo "$PR_HEAD" ;;
	"pr view"*comments*) echo '{"comments":[]}' | jq -r "$q" ;;
	"pr comment"*) printf '%s\n' "$@" >"$COMMENT" ;;
	"api repos/"*/pulls/7/files*) echo '[]' | jq -r "$q" ;;   # touches no protected path
	*) return 1 ;;
	esac; }
out="$(cd "$R" && gh() { fake_gh "$@"; } && export -f gh fake_gh && "$S/bin/verdict.sh" 7 qa pass "" "$PR_HEAD" 2>&1)"; check "K1 real verdict.sh: exits 0" 0 "$?"
has "K1 comment has sha=<PR HEAD>" "<!-- factory:qa:pass sha=$PR_HEAD -->" "$(cat "$tmp/comment" 2>/dev/null)"
check "K1 runs.jsonl row has sha=<PR HEAD>" "qa pr#7 pass sha=$PR_HEAD" "$(tail -n1 "$S/runs.jsonl" | jq -r '"\(.station) \(.ref) \(.result) \(.note)"')"
git -C "$R" switch -q evil

# #265: QA's mouse-loan checks run as on origin/main too. K1: a branch cut before #159 (its still-mine.sh refuses a PR waiting
# for the mouse, its mouse.sh writes no loan mark); K2: a branch with neither script. K6: on both, a mouse-loan QA run
# (still-mine, claim, still-mine, release, verdict) through $STATE/bin ends in a written verdict, with no stale line.
git -C "$R" switch -qc premouse old && printf '#!/usr/bin/env bash\necho branch-old stale; exit 1\n' | tee "$R/factory/bin/still-mine.sh" >"$R/factory/bin/mouse.sh" && git -C "$R" commit -qam premouse
git -C "$R" switch -qc noscripts old && git -C "$R" rm -q factory/bin/still-mine.sh factory/bin/mouse.sh && git -C "$R" commit -qm noscripts
export LABELS="$tmp/labels"   # PR #7's labels, one per line
mouse_gh() { local q="" a prev="" l; for a in "$@"; do [ "$prev" = --jq ] && q="$a"; prev="$a"; done
	case "$*" in
	"api -X DELETE "*) l="$(sed 's/%3A/:/g' <<<"${4##*/}")"; grep -qxF "$l" "$LABELS" || return 1; grep -vxF "$l" "$LABELS" >"$LABELS.n"; mv "$LABELS.n" "$LABELS" ;;
	"api -X POST "*) for a in "$@"; do case "$a" in "labels[]="*) grep -qxF "${a#labels[]=}" "$LABELS" || echo "${a#labels[]=}" >>"$LABELS" ;; esac; done ;;
	"api graphql"*|"pr comment"*) ;;
	"api "*labels*) jq -R '{name:.}' "$LABELS" | jq -s . | jq -r "$q" ;;
	"pr view"*) jq -R '{name:.}' "$LABELS" | jq -s --arg sha "$PR_HEAD" '{state:"OPEN",labels:.,headRefOid:$sha,comments:[]}' | jq -r "$q" ;;
	"api repos/"*/pulls/7/files*) echo '[]' | jq -r "$q" ;;
	*) return 1 ;;
	esac; }
for b in premouse noscripts; do
	git -C "$R" switch -q "$b"; printf '%s\n' factory:needs-human qa:needs-mouse qa:mouse-ok size:M >"$LABELS"; : >"$S/runs.jsonl"
	out="$(cd "$R" && gh() { mouse_gh "$@"; } && export -f gh mouse_gh && { "$S/bin/still-mine.sh" 7 qa qa && "$S/bin/mouse.sh" claim 7 &&
		"$S/bin/still-mine.sh" 7 qa qa && "$S/bin/mouse.sh" release 7 && "$S/bin/verdict.sh" 7 qa pass "" "$PR_HEAD"; } 2>&1)"
	check "K6 $b: the mouse-loan run ends in a verdict" 0 "$?"; has "K6 $b: verdict written" "VERDICT=pass" "$out"
	check "K1 $b: no stale line" 0 "$(jq -s '[.[]|select(.result=="stale")]|length' "$S/runs.jsonl")"
	check "K6 $b: approved" "factory:approved" "$(grep -x 'factory:[a-z-]*' "$LABELS")"
done
# K3: a later fix to still-mine.sh on origin/main is what the next run uses, on a branch that was not updated.
probe main-still-mine >"$tmp/seed/factory/bin/still-mine.sh" && git -C "$tmp/seed" commit -qam sm && git -C "$tmp/seed" push -q origin HEAD:main
out="$(cd "$R" && "$S/bin/still-mine.sh" 7 qa qa 2>&1)"; has "K3 runs main's newer still-mine.sh" "main-still-mine sha=$(git -C "$tmp/seed" rev-parse HEAD)" "$out"
# Until a script is on origin/main's launcher list (this PR, before merge), install does not link it and the branch's copy runs itself.
sed 's/ still-mine.sh mouse.sh\( artifact.sh\)*\( squeeze.sh\)*"$/"/' "$src/bin/ledger.sh" >"$tmp/seed/factory/bin/ledger.sh" && git -C "$tmp/seed" commit -qam old-list && git -C "$tmp/seed" push -q origin HEAD:main
git -C "$R" fetch -q origin && git -C "$R" switch -q evil && rm -rf "$S/bin"
out="$(cd "$R" && factory/bin/still-mine.sh 7 review review 2>&1)"; check "not yet on main's list: no link" no "$([ -L "$S/bin/still-mine.sh" ] && echo yes || echo no)"
has "not yet on main's list: runs this copy, loudly" "launcher does not run still-mine.sh yet; running this copy" "$out"
has "not yet on main's list: this copy ran" "could not read the stage of PR #7" "$out"

# Only the bookkeeping scripts go through the launcher.
ln -s ledger.sh "$S/bin/tick.sh"
out="$("$S/bin/tick.sh" 2>&1)"; check "other script refused" 1 "$?"; has "says it is not bookkeeping" "not a bookkeeping script" "$out"

# Bootstrap: until #195 is on main, main has no launcher; a copy started from a worktree runs itself with a warning.
git -C "$tmp/seed" rm -q factory/bin/ledger.sh && git -C "$tmp/seed" commit -qm no-ledger && git -C "$tmp/seed" push -q origin HEAD:main
git -C "$R" fetch -q origin && rm -rf "$S/bin"
out="$(cd "$R" && factory/bin/verdict.sh 7 2>&1)"; check "bootstrap: exits 0" 0 "$?"
has "bootstrap: runs this copy" "branch-evil" "$out"; has "bootstrap: warns" "has no factory/bin/ledger.sh yet" "$out"

[ "$fails" = 0 ] && echo "all ok" || { echo "$fails failed"; exit 1; }

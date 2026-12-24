#!/usr/bin/env bash
# Tests dead-claims.sh (#223) with a fake gh and a stub stage.sh, on a copy of factory/ in a temp repo (never touches the real $STATE).
# Run when dead-claims.sh changes: bash factory/tests/dead-claims-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory"
bin="$tmp/repo/factory/bin"
state="$tmp/repo/.git/factory"; mkdir -p "$state/nhip"
export FIX="$tmp/fix.json" CALLS="$tmp/calls"
printf '#!/usr/bin/env bash\necho "$1 $2 $3" >>"$CALLS"\n' >"$bin/stage.sh"
fails=0
check() { # name expected actual
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi
}
ago() { date -u -v-"$1"H +%FT%TZ; }

# Fake gh over $FIX: {items:[{number, pr, lane, claimed, branch?, sha?, body?, committed?}], branches:[{name, sha, committed}]}.
# Items at building are those with "claimed"; "pr" items are open PRs.
gh() {
	local q="" prev="" a url=""
	for a in "$@"; do [ "$prev" = --jq ] && q="$a"; case "$a" in repos/*) url="$a" ;; esac; prev="$a"; done
	case "$url" in
	*"/issues?state=open&labels=factory:building"*)
		jq '[.items[]|select(.claimed)|{number, pull_request:(if .pr then {} else null end), labels:[{name:"factory:building"},{name:("builder:"+.lane)}]}]' "$FIX" ;;
	*"/pulls?state=open"*) jq '[.items[]|select(.pr)|{number, head:{ref:.branch, sha:.sha}, body}]' "$FIX" ;;
	*"/events"*) n="$(cut -d/ -f5 <<<"$url")"
		jq --argjson n "$n" '[.items[]|select(.number==$n)|{event:"labeled", label:{name:"factory:building"}, created_at:.claimed}]' "$FIX" ;;
	*"/git/matching-refs/heads/"*) jq --arg p "${url##*/heads/}" '[.branches[]|select(.name|startswith($p))|{ref:("refs/heads/"+.name), object:{sha}}]' "$FIX" ;;
	*"/commits/"*) jq --arg s "${url##*/}" '(.items + .branches)[]|select(.sha==$s)|{commit:{committer:{date:.committed}}}' "$FIX" | head -c 10000 | jq -s '.[0]' ;;
	*) echo "fake gh: unknown '$*'" >&2; return 1 ;;
	esac | jq -r "$q"
}
export -f gh

jq -n --arg o4 "$(ago 4)" --arg o5 "$(ago 5)" --arg o2 "$(ago 2)" --arg o1 "$(ago 1)" '{
	branches: [{name:"factory/3-has-branch", sha:"b3", committed:$o4}, {name:"factory/6-checkpoint", sha:"b6", committed:$o1},
		{name:"factory/10-pr", sha:"s10", committed:$o5}, {name:"factory/11-pr", sha:"s11", committed:$o5},
		{name:"factory/12-pr", sha:"s12", committed:$o1}, {name:"factory/13-pr", sha:"s13", committed:$o5}],
	items: [
		{number:1, lane:"sonnet", claimed:$o4},
		{number:2, lane:"opus", claimed:$o4},
		{number:3, lane:"sonnet", claimed:$o5},
		{number:6, lane:"sonnet", claimed:$o4},
		{number:4, lane:"sonnet", claimed:$o4},
		{number:5, lane:"sonnet", claimed:$o2},
		{number:40, pr:true, lane:"sonnet", branch:"feature-x", sha:"s40", body:"Fixes #4", committed:$o5},
		{number:10, pr:true, lane:"sonnet", claimed:$o4, branch:"factory/10-pr", sha:"s10", body:"Closes #100", committed:$o5},
		{number:11, pr:true, lane:"opus", claimed:$o4, branch:"factory/11-pr", sha:"s11", body:"Closes #110", committed:$o5},
		{number:12, pr:true, lane:"sonnet", claimed:$o4, branch:"factory/12-pr", sha:"s12", body:"Closes #120", committed:$o1},
		{number:13, pr:true, lane:"sonnet", claimed:$o2, branch:"factory/13-pr", sha:"s13", body:"Closes #130", committed:$o5}
	]}' >"$FIX"
found() { "$bin/dead-claims.sh" "$@" 2>&1 | cut -d: -f1 | sort | paste -sd, -; }

# No lease: K1 (issues 1, 2; K4 both lanes) and K5 (PRs 10, 11) are dead. K2: 4 has an open PR (Fixes #4).
# K3: 5 was claimed 2 h ago. K6: PR 12 has a commit after the claim, PR 13 was claimed 2 h ago.
# Checkpoints (#4): 3's pushed branch has had no commit for 4 h, so it is dead too; 6 pushed a checkpoint 1 h ago, so it lives.
check "K1-K6 without a lease" "issue 1 sonnet,issue 2 opus,issue 3 sonnet,pr 10 sonnet,pr 11 opus" "$(found)"
check "#4 the dead checkpoint branch is named in the reason" 1 "$("$bin/dead-claims.sh" 2>&1 | grep -c '^issue 3 sonnet: .*pushed branch has had no commit')"
"$bin/dead-claims.sh" >/dev/null 2>&1; check "dead claims exit 0" 0 "$?"
# K6: a live opus build lease leaves the opus lane alone (issue 2 and PR 11).
echo '{"at":1}' >"$state/nhip/build-opus.lease"
check "K6 live lease" "issue 1 sonnet,issue 3 sonnet,pr 10 sonnet" "$(found)"
# K5/K1 return: one stage.sh call each, PR to rework, issue to ready (K7: the lane's claim.sh takes rework and ready again).
: >"$CALLS"; found --return >/dev/null
check "K5/K1 return" "issue 1 ready,issue 3 ready,pr 10 rework" "$(sort "$CALLS" | paste -sd, -)"
# Nothing dead → exit 1, nothing returned.
echo '{"at":1}' >"$state/nhip/build-sonnet.lease"; : >"$CALLS"
"$bin/dead-claims.sh" --return >/dev/null 2>&1; check "none exit 1" 1 "$?"
check "none returned" "" "$(cat "$CALLS")"
[ "$fails" = 0 ] && echo "all ok" || { echo "$fails failed"; exit 1; }

#!/usr/bin/env bash
# Tests dead-claims.sh (#223) with a fake gh and a stub stage.sh, on a copy of factory/ in a temp repo (never touches the real $STATE).
# Run when dead-claims.sh changes: bash factory/tests/dead-claims-test.sh
set -uo pipefail
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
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

# Fake gh over $FIX: {items:[{number, pr, lane, claimed, branch?, sha?, body?, committed?}], branches:[...]}.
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
	*"/git/matching-refs/heads/"*) jq --arg p "${url##*/heads/}" '[.branches[]|select(startswith($p))]' "$FIX" ;;
	*"/commits/"*) jq --arg s "${url##*/}" '.items[]|select(.sha==$s)|{commit:{committer:{date:.committed}}}' "$FIX" ;;
	*) echo "fake gh: unknown '$*'" >&2; return 1 ;;
	esac | jq -r "$q"
}
export -f gh

jq -n --arg o4 "$(ago 4)" --arg o5 "$(ago 5)" --arg o2 "$(ago 2)" --arg o1 "$(ago 1)" '{
	branches: ["factory/3-has-branch", "factory/10-pr", "factory/11-pr", "factory/12-pr", "factory/13-pr"],
	items: [
		{number:1, lane:"sonnet", claimed:$o4},
		{number:2, lane:"opus", claimed:$o4},
		{number:3, lane:"sonnet", claimed:$o4},
		{number:4, lane:"sonnet", claimed:$o4},
		{number:5, lane:"sonnet", claimed:$o2},
		{number:40, pr:true, lane:"sonnet", branch:"feature-x", sha:"s40", body:"Fixes #4", committed:$o5},
		{number:10, pr:true, lane:"sonnet", claimed:$o4, branch:"factory/10-pr", sha:"s10", body:"Closes #100", committed:$o5},
		{number:11, pr:true, lane:"opus", claimed:$o4, branch:"factory/11-pr", sha:"s11", body:"Closes #110", committed:$o5},
		{number:12, pr:true, lane:"sonnet", claimed:$o4, branch:"factory/12-pr", sha:"s12", body:"Closes #120", committed:$o1},
		{number:13, pr:true, lane:"sonnet", claimed:$o2, branch:"factory/13-pr", sha:"s13", body:"Closes #130", committed:$o5}
	]}' >"$FIX"
found() { "$bin/dead-claims.sh" "$@" 2>&1 | cut -d: -f1 | sort | paste -sd, -; }

# No lease: K1 (issues 1, 2; K4 both lanes) and K5 (PRs 10, 11) are dead. K2: 3 has a branch, 4 has an open PR (Fixes #4).
# K3: 5 was claimed 2 h ago. K6: PR 12 has a commit after the claim, PR 13 was claimed 2 h ago.
check "K1-K6 without a lease" "issue 1 sonnet,issue 2 opus,pr 10 sonnet,pr 11 opus" "$(found)"
"$bin/dead-claims.sh" >/dev/null 2>&1; check "dead claims exit 0" 0 "$?"
# K6: a live opus build lease leaves the opus lane alone (issue 2 and PR 11).
echo '{"at":1}' >"$state/nhip/build-opus.lease"
check "K6 live lease" "issue 1 sonnet,pr 10 sonnet" "$(found)"
# K5/K1 return: one stage.sh call each, PR to rework, issue to ready (K7: the lane's claim.sh takes rework and ready again).
: >"$CALLS"; found --return >/dev/null
check "K5/K1 return" "issue 1 ready,pr 10 rework" "$(sort "$CALLS" | paste -sd, -)"
# Nothing dead → exit 1, nothing returned.
echo '{"at":1}' >"$state/nhip/build-sonnet.lease"; : >"$CALLS"
"$bin/dead-claims.sh" --return >/dev/null 2>&1; check "none exit 1" 1 "$?"
check "none returned" "" "$(cat "$CALLS")"
[ "$fails" = 0 ] && echo "all ok" || { echo "$fails failed"; exit 1; }

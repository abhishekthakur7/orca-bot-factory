#!/usr/bin/env bash
# Precheck of the release station (lean flow, Task 4): prints the next release and exits 0, or exits 1 when there is none.
#   hotfix <pr> <version>       a merged PR labelled `hotfix` that no v* tag contains yet; version = last v* tag, patch + 1
#   milestone <n> <version>     a milestone closed since FACTORY_RELEASE_SINCE whose description has "Version: x.y.z", not tagged yet
# A closed milestone without a Version: line, or whose version a hotfix already took or is below the last release, is never
# released; it is reported once in logs/errors.log. A release that failed ($STATE/releases/<v>/failed) is offered again only
# after FACTORY_RELEASE_RETRY_H hours (default 6), so a broken build does not rebuild every 5 minutes.
# Test: factory/tests/release-test.sh
. "$(dirname "$0")/lib.sh"
since="${FACTORY_RELEASE_SINCE:-2026-12-07}"
git -C "$REPO_ROOT" fetch -q --tags origin 2>/dev/null || true
mkdir -p "$STATE_DIR/releases" "$STATE_DIR/logs"
tagged() { git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/v$1" >/dev/null; }
last_tag() { git -C "$REPO_ROOT" tag -l 'v[0-9]*.[0-9]*.[0-9]*' | sort -V | tail -1; }
waiting() { local f="$STATE_DIR/releases/$1/failed"; [ -f "$f" ] && [ $(( $(date +%s) - $(cat "$f" 2>/dev/null || echo 0) )) -lt $(( ${FACTORY_RELEASE_RETRY_H:-6} * 3600 )) ]; }
once() { [ -f "$STATE_DIR/releases/.$1" ] || { echo "$(now) has-release: $2" >>"$STATE_DIR/logs/errors.log"; touch "$STATE_DIR/releases/.$1"; }; }

# Hotfixes first: they must not wait for their milestone.
while read -r pr oid; do
	[ -n "$pr" ] || continue
	git -C "$REPO_ROOT" cat-file -e "$oid^{commit}" 2>/dev/null || git -C "$REPO_ROOT" fetch -q origin "$oid" 2>/dev/null || continue
	[ -z "$(git -C "$REPO_ROOT" tag --contains "$oid" -l 'v*')" ] || continue
	lt="$(last_tag)"; [ -n "$lt" ] || { echo "$(now) has-release: hotfix PR #$pr merged but there is no v* tag to count a patch from" >>"$STATE_DIR/logs/errors.log"; continue; }
	IFS=. read -r ma mi pa <<<"${lt#v}"
	waiting "$ma.$mi.$((pa + 1))" && continue
	echo "hotfix $pr $ma.$mi.$((pa + 1))"; exit 0
done < <(gh pr list -R "$FACTORY_REPO" --state merged --label hotfix --limit 50 --json number,mergedAt,mergeCommit \
	| jq -r --arg s "$since" '[.[] | select(.mergedAt >= $s)] | sort_by(.mergedAt)[] | "\(.number) \(.mergeCommit.oid)"')

while IFS=$'\x1f' read -r n ver title; do
	[ -n "$n" ] || continue
	if [ -z "$ver" ]; then
		once "no-version-$n" "milestone $n ($title) closed without a \"Version: x.y.z\" line in its description: not released"
		continue
	fi
	if tagged "$ver"; then
		r="$(cat "$STATE_DIR/releases/$ver/ref" 2>/dev/null || true)"
		[ -z "$r" ] || [ "$r" = "milestone $n" ] || once "taken-$n" "milestone $n ($title) has Version: $ver, already released by $r: not released; give it a new version"
		continue
	fi
	lt="$(last_tag)"; lt="${lt#v}"
	if [ -n "$lt" ] && [ "$(printf '%s\n%s\n' "$ver" "$lt" | sort -V | tail -1)" != "$ver" ]; then
		once "below-$n-$ver" "milestone $n ($title) has Version: $ver, below the last release $lt: not released; give it a higher version"
		continue
	fi
	waiting "$ver" && continue
	echo "milestone $n $ver"; exit 0
done < <(gh api "repos/$FACTORY_REPO/milestones?state=closed&sort=updated&direction=desc&per_page=50" \
	| jq -r --arg s "$since" '[.[] | select((.closed_at // "") >= $s)] | sort_by(.closed_at)[]
		| [.number, ((.description // "") | gsub("\r"; "") | [match("(?m)^Version: *([0-9]+\\.[0-9]+\\.[0-9]+) *$").captures[0].string] | first // ""), .title] | map(tostring) | join("\u001f")')
exit 1

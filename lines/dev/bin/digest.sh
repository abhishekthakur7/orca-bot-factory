#!/usr/bin/env bash
# Daily summary (lean flow, 2026-12-07): one read-only comment on the digest issue (GitHub mobile notifies you).
# Nothing in it asks the owner anything: the owner's only decision is the design batch Monica sends.
# Sections: shipped (merged in 24 h), released (release runs in 24 h), parked PRs with the reason (last check send-back),
# "Real Mac" lines of the designs closed in 24 h (checked on the owner's Mac, never blocking), proposals waiting for the
# next design batch (factory:idea), then the pipeline counts.
# Test: factory/tests/digest-test.sh
. "$(dirname "$0")/lib.sh"
digest="$(digest_issue)"
[ -n "$digest" ] || die "no digest issue (label factory:digest): run factory/bin/setup-github.sh"
since="$(date -u -v-1d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '1 day ago' +%Y-%m-%dT%H:%M:%SZ)"
mkdir -p "$STATE_DIR/digest"; out="$STATE_DIR/digest/$(date +%F).md"
none() { local t; t="$(cat)"; if [ -n "$t" ]; then printf '%s\n' "$t"; else echo "- none"; fi; }
{
	echo "## 📋 Daily summary $(date '+%Y-%m-%d')"
	echo; echo "### Shipped"
	{ gh pr list -R "$FACTORY_REPO" --state merged --search "merged:>=$since" --limit 100 --json number,title \
		| jq -r '.[] | "- #\(.number) \(.title)"' || true; } | none
	echo; echo "### Released"
	{ jq -r --arg s "$since" 'select(.station == "release" and .time >= $s and (.result | IN("live","rolled-back","failed")))
		| "- \(.ref) \(.result)\(if .note then ": " + .note else "" end)"' "$RUNS" 2>/dev/null || true; } | none
	echo; echo "### Parked"
	# The reason is the first line of the last check send-back's report (after its heading).
	{ gh pr list -R "$FACTORY_REPO" --state open --label factory:parked --limit 50 --json number,title,comments \
		| jq -r '.[] | "- PR #\(.number) \(.title): " + ([.comments[].body | select(test("\\A<!-- factory:check:changes"))] | last // ""
			| split("\n") | map(select(length > 0 and (startswith("<!--") or startswith("###")) == false)) | first // "(no check report)")' || true; } | none
	echo; echo "### Real Mac checks"
	{ gh issue list -R "$FACTORY_REPO" --state closed --search "closed:>=$since" --limit 100 --json number,title,body \
		| jq -r '.[] | (.body // "" | [match("(?:^|\\n)Real Mac: *([^\\n]+)").captures[0].string] | first // "") as $r
			| select($r != "" and ($r | ascii_downcase | startswith("none") | not)) | "- #\(.number) \(.title): \($r)"' || true; } | none
	echo; echo "### Proposals for the next design batch"
	{ gh issue list -R "$FACTORY_REPO" --state open --label factory:idea --limit 50 --json number,title \
		| jq -r '.[] | "- #\(.number) \(.title)"' || true; } | none
	echo; echo "### In the pipeline"
	for s in ready building check approved parked; do
		c="$(gh issue list -R "$FACTORY_REPO" --state open --label "factory:$s" --json number --jq length 2>/dev/null || true)"; echo "- $s: ${c:-unknown}"
	done
	echo; echo "_Read only: nothing here needs an answer._"
} > "$out"
gh issue comment "$digest" -R "$FACTORY_REPO" --body-file "$out" >/dev/null
cat "$out"

#!/usr/bin/env bash
# Tests how digest.sh and setup-github.sh find the digest issue (#126), with a fake gh, on a copy of factory/ in a temp repo.
# Run when digest_issue, digest.sh or the digest part of setup-github.sh changes: bash factory/tests/digest-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory" && rm -f "$tmp/repo/factory/project.env"
bin="$tmp/repo/factory/bin"; env="$tmp/repo/.git/factory/project.env"; mkdir -p "$tmp/repo/.git/factory"
export ISSUES="$tmp/issues" CREATED="$tmp/created" COMMENTS="$tmp/comments"   # ISSUES: one line per issue "<number> <open|closed> [digest]"
export FACTORY_PROJECT_ID=P FACTORY_PROJECT_NUMBER=1   # skip creating the GitHub Project
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
# Fake gh. LAG=1: a label lookup sees no issue yet (index lag right after creation). GH_FAIL=1: every command fails; GH_FAIL_API=1: only `gh api` fails.
gh() { [ -z "${GH_FAIL:-}" ] || { echo "HTTP 401: Bad credentials" >&2; return 1; }
	[ -z "${GH_FAIL_API:-}" ] || [ "$1" != api ] || { echo "HTTP 401: Bad credentials" >&2; return 1; }
	local q="" a; for a in "$@"; do [ "${prev:-}" = --jq ] && q="$a"; prev="$a"; done; prev=""
	case "$1 ${2:-}" in
	"api repos/acme/app/issues?"*)
		if [ -n "${LAG:-}" ]; then echo '[]'; else awk '$2=="open" && $3=="digest" {print $1}' "$ISSUES" | jq -R '{number:tonumber}' | jq -s .; fi | jq -r "$q" ;;
	"api repos/acme/app/issues/"*)
		local n="${2##*/}" st; st="$(awk -v n="$n" '$1==n {print $2}' "$ISSUES")"
		[ -n "$st" ] || { echo "HTTP 404: Not Found" >&2; return 1; }
		jq -n --arg s "$st" '{state:$s}' | jq -r "$q" ;;
	"issue create")
		local n=$(( $(wc -l <"$ISSUES") + 100 )); echo "$n open digest" >>"$ISSUES"; echo "$n" >>"$CREATED"
		echo "https://github.com/acme/app/issues/$n" ;;
	"issue comment") echo "$3" >>"$COMMENTS" ;;
	# The daily summary's reads (lean flow): answered from $SUM when it is set.
	"pr list") [ -n "${SUM:-}" ] || return 0; case "$*" in *merged*) cat "$SUM/merged.json" ;; *factory:parked*) cat "$SUM/parked.json" ;; esac ;;
	"issue list") [ -n "${SUM:-}" ] || return 0; case "$*" in *factory:idea*) cat "$SUM/ideas.json" ;; *closed*) cat "$SUM/closed.json" ;; esac ;;
	"project field-list") echo '{"fields":[]}' ;;
	*) : ;;   # label create, issue pin, and digest.sh's reads (all have `|| true`)
	esac; }
export -f gh
reset() { : >"$ISSUES"; : >"$CREATED"; : >"$COMMENTS"; rm -f "$env"; }
lines() { wc -l <"$1" | tr -d ' '; }
saved() { sed -n 's/^FACTORY_DIGEST_ISSUE=//p' "$env"; }

# QA K3 (#152): run setup twice while the label lookup lags: the second run reuses the saved number, no second issue.
reset
LAG=1 "$bin/setup-github.sh" >/dev/null 2>&1; check "K3 run 1 exits 0" 0 "$?"
first="$(saved)"; check "K3 run 1 creates 1 issue" 1 "$(lines "$CREATED")"
LAG=1 "$bin/setup-github.sh" >/dev/null 2>&1; check "K3 run 2 exits 0" 0 "$?"
check "K3 run 2 creates no more" 1 "$(lines "$CREATED")"; check "K3 run 2 keeps the saved number" "$first" "$(saved)"

# K3: no project.env yet but an issue labeled factory:digest exists: use it, create nothing.
reset; echo "151 open digest" >"$ISSUES"
"$bin/setup-github.sh" >/dev/null 2>&1; check "K3 no env: exits 0" 0 "$?"
check "K3 no env: creates nothing" 0 "$(lines "$CREATED")"; check "K3 no env: saves #151" 151 "$(saved)"

# The saved number points at a closed issue: drop it, use the open labeled issue (review suggestion).
reset; printf '%s\n' "90 closed digest" "151 open digest" >"$ISSUES"; echo "FACTORY_DIGEST_ISSUE=90" >"$env"
"$bin/setup-github.sh" >/dev/null 2>&1; check "closed issue: setup saves #151" 151 "$(saved)"
check "closed issue: setup creates nothing" 0 "$(lines "$CREATED")"
echo "FACTORY_DIGEST_ISSUE=90" >"$env"; "$bin/digest.sh" >/dev/null 2>&1; check "closed issue: digest exits 0" 0 "$?"
check "closed issue: digest posts to #151" 151 "$(cat "$COMMENTS")"

# K1: digest.sh posts exactly one comment on the digest issue.
reset; echo "151 open digest" >"$ISSUES"
"$bin/digest.sh" >/dev/null 2>&1; check "K1 exits 0" 0 "$?"; check "K1 posts 1 comment to #151" 151 "$(cat "$COMMENTS")"

# K2: no digest issue: exit 1, point to the setup command, post nothing.
reset
out="$("$bin/digest.sh" 2>&1)"; check "K2 exits 1" 1 "$?"; check "K2 posts nothing" 0 "$(lines "$COMMENTS")"
case "$out" in *"setup-github.sh"*) ok=yes ;; *) ok=no ;; esac; check "K2 points to setup" yes "$ok"

# gh fails (signed out): nothing posted, setup creates no duplicate issue.
reset; echo "FACTORY_DIGEST_ISSUE=151" >"$env"
GH_FAIL=1 "$bin/digest.sh" >/dev/null 2>&1; rc=$?; check "gh fails: digest exits non-zero" yes "$([ "$rc" -ne 0 ] && echo yes || echo no)"
check "gh fails: digest posts nothing" 0 "$(lines "$COMMENTS")"
reset; echo "FACTORY_DIGEST_ISSUE=151" >"$env"
GH_FAIL_API=1 "$bin/setup-github.sh" >/dev/null 2>&1; rc=$?; check "gh fails: setup exits non-zero" yes "$([ "$rc" -ne 0 ] && echo yes || echo no)"
check "gh fails: setup creates nothing" 0 "$(lines "$CREATED")"

# summary_sections (lean flow): one read-only daily summary: shipped, released, parked with the reason, Real Mac checks,
# proposals for the next design batch; nothing in it asks the owner anything.
reset; echo "151 open digest" >"$ISSUES"; export SUM="$tmp/sum"; mkdir -p "$SUM"
echo '[{"number":401,"title":"Puff waves back"}]' >"$SUM/merged.json"
jq -n --arg b "$(printf '<!-- factory:check:changes sha=%s -->\n### check · changes\n\nDone when line 2 not met: the wave never ends.\n' "$(printf 'a%.0s' {1..40})")" \
	'[{"number":402,"title":"Wave timing","comments":[{"body":"hello"},{"body":$b}]}]' >"$SUM/parked.json"
echo '[{"number":403,"title":"Faster first words","body":"Size: small\nReal Mac: first words under 1.2 s on the Neural Engine\n"},
       {"number":405,"title":"Copy fix","body":"Size: chore\nReal Mac: none\n"}]' >"$SUM/closed.json"
echo '[{"number":404,"title":"Puff hums while you type"}]' >"$SUM/ideas.json"
mkdir -p "$tmp/repo/.git/factory"
printf '{"time":"%s","station":"release","ref":"v0.1.3","result":"live","rounds":0,"note":"on acme/app:mac, tagged v0.1.3, smoke green"}\n' "$(date -u +%FT%TZ)" >"$tmp/repo/.git/factory/runs.jsonl"
"$bin/digest.sh" >"$tmp/summary.md" 2>&1; check "summary exits 0" 0 "$?"
f="$tmp/summary.md"
for h in "Shipped" "Released" "Parked" "Real Mac checks" "Proposals for the next design batch"; do
	check "summary_sections: $h" 1 "$(grep -c "^### $h" "$f")"
done
check "summary: shipped item" 1 "$(grep -c '#401 Puff waves back' "$f")"
check "summary: released item" 1 "$(grep -c 'v0.1.3 live' "$f")"
check "summary: parked with its reason" 1 "$(grep -c '#402 Wave timing.*the wave never ends' "$f")"
check "summary: Real Mac line, none skipped" "1 0" "$(grep -c '#403 Faster first words.*Neural Engine' "$f") $(grep -c '#405' "$f")"
check "summary: proposal" 1 "$(grep -c '#404 Puff hums while you type' "$f")"
check "summary: asks the owner nothing" "0 0" "$(grep -c 'Waiting on the owner' "$f") $(grep -c '?$' "$f")"
unset SUM

[ "$fails" -eq 0 ] && echo "digest-test: all passed" || { echo "digest-test: $fails failed"; exit 1; }

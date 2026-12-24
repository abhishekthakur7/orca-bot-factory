#!/usr/bin/env bash
# Tests artifact.sh add (the bot-artifacts/1 store in $STATE/artifacts), in a temp repo.
# Run when artifact.sh changes: bash factory/tests/artifact-test.sh
set -Eeuo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git -C "$tmp" init -q && cp -R "$src" "$tmp/factory"
cd "$tmp"
fail() { echo "FAIL: $*" >&2; exit 1; }
A=".git/factory/artifacts"; IDX="$A/index.jsonl"
add() { factory/bin/artifact.sh add "$@"; }
last() { tail -1 "$IDX" | jq -r "$1"; }

printf 'PNGDATA' > shot.png; printf '# Review\n' > review-339.md; printf '<h1>x</h1>' > landing.html; printf 'DMG' > Puff-0.1.4.dmg
id1="$(add --issue 101 shot.png)"
[ -n "$id1" ] || fail "add must print the id"
[ "$(last .kind)" = media ] || fail "png is media: $(tail -1 "$IDX")"
[ "$(last .schema)|$(last .op)|$(last .title)|$(last .issue)|$(last .size)" = "bot-artifacts/1|add|shot|101|7" ] || fail "line: $(tail -1 "$IDX")"
p="$(last .path)"; [ -f "$A/$p" ] || fail "file must be copied into the store: $p"
case "$p" in files/????-??-??/"$id1"-shot.png) ;; *) fail "path must be files/<day>/<id>-<name>: $p" ;; esac
[ "$(last .bot)|$(last .station)" = "owner|owner" ] || fail "outside a bot worktree the maker is the owner"

add https://claude.ai/design/abc >/dev/null; [ "$(last .kind)|$(last .url)" = "design|https://claude.ai/design/abc" ] || fail "claude design link is design"
add https://foo.itch.io/puff >/dev/null; [ "$(last .kind)" = link ] || fail "other url is link"
add review-339.md >/dev/null; [ "$(last .kind)" = doc ] || fail "md is doc"
add landing.html >/dev/null; [ "$(last .kind)" = page ] || fail "html is page"
add Puff-0.1.4.dmg >/dev/null; [ "$(last .kind)|$(last .title)" = "build|Puff-0.1.4" ] || fail "dmg is build"
add --kind design --title $'Board "A"\nsecond line' --pr 336 --note 'chosen' shot.png >/dev/null
[ "$(last .kind)|$(last .pr)|$(last .note)" = "design|336|chosen" ] || fail "--kind/--pr/--note: $(tail -1 "$IDX")"
[ "$(last .title)" = $'Board "A"\nsecond line' ] || fail "quotes and newlines must survive"
jq -e . "$IDX" >/dev/null || fail "every line must be valid JSON"
add --bot Erlich --station design https://claude.ai/design/x >/dev/null; [ "$(last .bot)|$(last .station)" = "Erlich|design" ] || fail "--bot/--station"

long="$(printf 'x%.0s' $(seq 5000))"
add --title "$long" --note "$long" https://x.io/long >/dev/null
[ "$(last '.title | length')" -le 200 ] && [ "$(last '.note | length')" -le 1000 ] || fail "title and note are capped so one add stays one small write"
printf '{"schema":"bot-artifacts/1","op":"add","id":"cut"' >> "$IDX"
add https://x.io/after-cut >/dev/null
[ "$(last .url)" = https://x.io/after-cut ] || fail "an add after a cut last line starts on its own line: $(tail -1 "$IDX")"
r=0; add nope.png 2>/dev/null || r=$?; [ "$r" = 2 ] || fail "a missing file must exit 2, got $r"
r=0; FACTORY_ARTIFACT_MAX=3 add shot.png 2>/dev/null || r=$?; [ "$r" = 2 ] || fail "a file over the limit must exit 2, got $r"
a="$(add shot.png)"; b="$(add shot.png)"; [ "$a" != "$b" ] || fail "ids must differ"

# A bot worktree is named after its role (bot-<role>-<time>-…): station is the role, bot from roles/<role>.md ("· bot <Name>"),
# else from stations.tsv (key or section column).
git -C "$tmp" commit -q --allow-empty -m x
inwt() { local w="$tmp-wt/bot-$1-20261206T120000-42-1234"; git -C "$tmp" worktree add -q "$w" 2>/dev/null; cp -R "$tmp/factory" "$w/" 2>/dev/null || true
	( cd "$w" && factory/bin/artifact.sh add "$tmp/review-339.md" >/dev/null ); }
inwt reviewer; [ "$(last .station)|$(last .bot)" = "reviewer|Gilfoyle" ] || fail "reviewer worktree: $(tail -1 "$IDX")"
inwt designer; [ "$(last .station)|$(last .bot)" = "designer|Erlich" ] || fail "designer worktree (not in stations.tsv): $(tail -1 "$IDX")"
inwt builder-sonnet; [ "$(last .station)|$(last .bot)" = "builder-sonnet|Dinesh" ] || fail "builder worktree: $(tail -1 "$IDX")"
inwt check; [ "$(last .station)|$(last .bot)" = "check|Gilfoyle" ] || fail "a station key still works: $(tail -1 "$IDX")"
# Called by another checkout's path (factory-live, the main checkout) from inside a bot worktree: the worktree you stand in wins.
w="$tmp-wt/bot-reviewer-20261206T130000-42-99"; git -C "$tmp" worktree add -q "$w" 2>/dev/null
( cd "$w" && "$tmp/factory/bin/artifact.sh" add "$tmp/review-339.md" >/dev/null )
[ "$(last .station)|$(last .bot)" = "reviewer|Gilfoyle" ] || fail "the caller's worktree, not the script's: $(tail -1 "$IDX")"
rm -rf "$tmp-wt"
echo "ok"

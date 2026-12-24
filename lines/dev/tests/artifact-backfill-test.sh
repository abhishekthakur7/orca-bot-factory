#!/usr/bin/env bash
# Tests artifact-backfill.py: one import of the old factory files into the artifact store; a rerun adds nothing.
# Run when artifact-backfill.py changes: bash factory/tests/artifact-backfill-test.sh
set -Eeuo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git -C "$tmp" init -q && cp -R "$src" "$tmp/factory"
cd "$tmp"
fail() { echo "FAIL: $*" >&2; exit 1; }
S=".git/factory"; IDX="$S/artifacts/index.jsonl"
mkdir -p "$S/evidence-wt/pr-362/design" "$S/design/38/src" "$S/design/40" "$S/arch" "$S/evidence-wt/pr-105/qa/x" "$S/evidence/pr-999"
printf 'PNG' > "$S/design/38/A-1-menu.png"; printf 'JS' > "$S/design/38/src/fur.js"; printf '# D' > "$S/design/38/README.md"
printf 'PNG' > "$S/design/40/puff-board.png"
printf '# A' > "$S/arch/38.md"; printf '# C' > "$S/arch/38-critic.md"
printf '# S' > "$S/summary-100.md"; printf '# R' > "$S/review-140-23304156.md"; printf '# P' > "$S/review-110-b797bbe3-pending.md"
printf 'J' > "$S/evidence-wt/pr-105/qa/x/shot.jpg"; printf 'J' > "$S/evidence-wt/pr-362/design/c.jpg"
git -C "$S/evidence-wt" init -q && git -C "$S/evidence-wt" add -A && GIT_COMMITTER_DATE="2026-11-02T10:00:00Z" git -C "$S/evidence-wt" -c user.name=t -c user.email=t@t commit -qm e
python3 factory/bin/artifact-backfill.py >/dev/null
q() { jq -rs "$1" "$IDX"; }
[ "$(q 'length')" = 9 ] || fail "9 imports expected: $(cat "$IDX")"
[ "$(q '[.[]|select(.title=="A-1-menu")][0]|"\(.kind)|\(.issue)|\(.bot)"')" = "media|38|Erlich" ] || fail "design image"
[ "$(q '[.[]|select(.title=="puff-board")][0].kind')" = design ] || fail "a board is design"
[ "$(q '[.[]|select(.title=="Architecture #38")][0]|"\(.kind)|\(.issue)|\(.bot)"')" = "doc|38|Richard" ] || fail "arch note"
[ "$(q '[.[]|select(.title=="Architecture critique #38")]|length')" = 1 ] || fail "critique"
[ "$(q '[.[]|select(.title=="Summary #100")][0]|"\(.issue)|\(.bot)"')" = "100|Dinesh" ] || fail "summary"
[ "$(q '[.[]|select(.title=="Review PR #140")][0]|"\(.pr)|\(.bot)"')" = "140|Gilfoyle" ] || fail "review"
[ "$(q '[.[]|select(.title=="Evidence PR #105")][0]|"\(.kind)|\(.pr)|\(.url)"')" = "link|105|https://github.com/acme/app/tree/factory-evidence/pr-105" ] || fail "evidence link: $(cat "$IDX")"
[ "$(q '[.[]|select(.title=="Design concepts #362")][0]|"\(.kind)|\(.issue)|\(.bot)"')" = "design|362|Gavin" ] || fail "design-only evidence folder"
[ "$(q '[.[]|select(.title|test("fur|pending|999"))]|length')" = 0 ] || fail "scripts, pending reviews and unpublished evidence are skipped"
[ "$(q '[.[]|select(.title=="Evidence PR #105")][0].time')" = "2026-11-02T10:00:00Z" ] || fail "an evidence folder's time is its last commit, not the checkout's mtime"
q '.[]|select(.path)|.path' | while read -r p; do [ -f "$S/artifacts/$p" ] || fail "copied file missing: $p"; done
python3 factory/bin/artifact-backfill.py >/dev/null
[ "$(q 'length')" = 9 ] || fail "a rerun must add nothing"
# A stop midway (here an unreadable file) keeps the lines of what was already copied; the rerun adds only the rest.
mkdir -p "$S/design/41"; for f in a b c; do printf 'PNG' > "$S/design/41/$f.png"; done; chmod 000 "$S/design/41/b.png"
python3 factory/bin/artifact-backfill.py >/dev/null 2>&1 && fail "an unreadable file must stop the import"
[ "$(q '[.[]|select(.issue==41)]|length')" = 1 ] || fail "the file copied before the stop keeps its line: $(q '[.[]|select(.issue==41)|.title]')"
chmod 644 "$S/design/41/b.png"; python3 factory/bin/artifact-backfill.py >/dev/null
[ "$(q '[.[]|select(.issue==41)|.title]|sort|join(",")')" = "a,b,c" ] || fail "the rerun adds the rest once: $(q '[.[]|select(.issue==41)|.title]')"
echo ok

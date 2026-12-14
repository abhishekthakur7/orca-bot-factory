#!/usr/bin/env bash
# The bookkeeping scripts (verdict, stage, label, ship, claim, lease), QA's mouse-loan checks (still-mine, mouse: #265),
# the real-use tools (real-use-ready, menu: #208, a PR branch cut before them has neither)
# and the end-of-run cleanup (bot-cleanup, #275: RUN.md step 5 runs from the owner's checkout otherwise, which nothing
# updates) always run as they are on the newest origin/main,
# never as they are in the checked-out branch (#195). Otherwise a run that did `gh pr checkout` runs the PR's copy: a branch
# cut before a fix keeps the books the old way (#107 lost sha= twice), and a PR that edits factory/bin/ changes how it is judged.
# Installed as $STATE/bin/ledger.sh, with one symlink per script ($STATE/bin/verdict.sh → ledger.sh), outside every worktree:
#   $STATE/bin/<script>.sh args…  read origin/main's HEAD, snapshot its factory/ into $STATE/main/<sha>/ once, run <script>.sh there.
#   ledger.sh install              (re)install $STATE/bin from origin/main's copy of this file (brief.sh does it every run).
# origin/main cannot be read: stop with an error, never fall back to an older copy. For still-mine.sh that error is exit 2
# ("could not read the stage": skip the heavy step and say so, RUN.md 3a), never 1 ("the PR left the stage": stop silently). lib.sh sends a bookkeeping script started
# from a worktree here too. FACTORY_LEDGER_DIRECT=1 runs the copy that was called
# (factory/tests, and the one production call: bot-workspace.sh releasing the lease of a run its sign-in check stopped, #253).
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
die() { echo "factory: ledger: $*" >&2; [ "${0##*/}" != still-mine.sh ] || exit 2; exit 1; }
SCRIPTS="verdict.sh stage.sh label.sh ship.sh claim.sh lease.sh bot-cleanup.sh real-use-ready.sh menu.sh still-mine.sh mouse.sh artifact.sh squeeze.sh"
base="${FACTORY_BASE:-main}"
common="$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)" || die "not inside a git repository: $0"
bin="$common/factory/bin"
git_() { git -C "$common" "$@"; }
# The scripts that judge a PR (the gate, and open-pr.sh, which picks the PR's next stage) run as main's copy too, so a PR
# that edits them is never graded by its own edited version. Own line: install reads both lists.
JUDGES="gate.sh open-pr.sh"

if [ "${1:-}" = install ]; then
	mkdir -p "$bin"
	tmp="$bin/.ledger.$$"
	git_ show "origin/$base:factory/bin/ledger.sh" >"$tmp" 2>/dev/null || { rm -f "$tmp"; die "origin/$base has no factory/bin/ledger.sh"; }
	chmod +x "$tmp"
	if cmp -s "$tmp" "$bin/ledger.sh"; then rm -f "$tmp"; else mv "$tmp" "$bin/ledger.sh"; fi # rename: a running copy keeps its file
	# Link only the scripts the installed launcher (origin/main's) accepts, not this copy's list: a branch that adds one must not
	# get a link main's launcher refuses; without a link, lib.sh runs the branch's own copy (#265).
	for s in $(sed -nE 's/^(SCRIPTS|JUDGES)="(.*)"$/\2/p' "$bin/ledger.sh"); do [ -L "$bin/$s" ] || ln -sf ledger.sh "$bin/$s"; done
	exit 0
fi

name="${0##*/}"
case " $SCRIPTS $JUDGES " in *" $name "*) ;; *) die "'$name' is not a bookkeeping script ($SCRIPTS $JUDGES)" ;; esac
# The newest origin/main: ls-remote takes no lock, so parallel runs do not trip over each other's fetch.
# Three tries: one GitHub hiccup must not leave a lease (lease.sh done) in place until its TTL.
for i in 1 2 3; do
	sha="$(git_ ls-remote origin "refs/heads/$base" | cut -f1)" || true
	[[ "$sha" =~ ^[0-9a-f]{40}$ ]] && break; [ "$i" = 3 ] || sleep "$i"
done
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "could not read origin/$base (offline or gh/git auth?); $name not run, run it again later."
if ! git_ cat-file -e "$sha^{commit}" 2>/dev/null; then
	for i in 1 2 3; do git_ fetch -q origin "$base" 2>/dev/null && break; sleep "$i"; done
	git_ cat-file -e "$sha^{commit}" 2>/dev/null || die "could not fetch origin/$base ($sha); $name not run, run it again later."
fi
snap="$common/factory/main/$sha"
if [ ! -d "$snap" ]; then
	tmp="$snap.tmp.$$"; mkdir -p "$tmp"
	git_ archive "$sha" factory | tar -x -C "$tmp" || { rm -rf "$tmp"; die "could not snapshot factory/ at $sha"; }
	[ -d "$snap" ] && rm -rf "$tmp" || mv "$tmp" "$snap"
	# Older snapshots: a run may still be inside one, so only those unused for a day go (each use touches its snapshot).
	find "$common/factory/main" -mindepth 1 -maxdepth 1 -type d -mtime +1 ! -name "$sha" -exec rm -rf {} + 2>/dev/null || true
fi
touch "$snap" # marks it in use for the cleanup above
# The caller's worktree stays the repo root (logs name it; ship.sh runs git there); outside the repo, the main checkout.
if [ -z "${FACTORY_REPO_ROOT:-}" ]; then
	top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
	if [ -n "$top" ] && [ "$(git -C "$top" rev-parse --path-format=absolute --git-common-dir)" = "$common" ]; then
		FACTORY_REPO_ROOT="$top"
	else FACTORY_REPO_ROOT="$(dirname "$common")"; fi
fi
FACTORY_REPO_ROOT="$FACTORY_REPO_ROOT" FACTORY_LEDGER_SHA="$sha" exec bash "$snap/factory/bin/$name" "$@"

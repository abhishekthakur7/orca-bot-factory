#!/usr/bin/env bash
# Brings a repository's factory/ to this version and makes it run, in one step. The Bot Factory panel's Update runs this.
#   update.sh <path to your repo>
# Nhịp runs factory/ from origin/<base>, so the update is made there, in a temporary worktree: install.sh, a syntax check, one
# commit that touches only factory/, a plain push (never forced). A push GitHub refuses becomes a branch and a pull request.
# Your checkout is only fast-forwarded, when that is possible without touching your work. A factory that is not on
# origin/<base> yet, or that install.sh did not write, is left alone.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" GIT_TERMINAL_PROMPT=0
here="$(cd "$(dirname "$0")" && pwd -P)"
die() { echo "update.sh: $*" >&2; exit 1; }
[ $# = 1 ] || { echo "usage: update.sh <path to your repo>" >&2; exit 2; }
repo="$(cd "$1" && pwd -P)"
g() { git -C "$repo" "$@"; }
field() { sed -n "s/^$1 //p" <<<"$2" | head -1; }
version="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$here/orca-plugin.json" | head -1)"
base="$(g symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"; base="${base:-main}"
g fetch -q origin "$base" || die "could not reach origin; nothing changed"
from="$(g rev-parse FETCH_HEAD)"
was="$(g show "$from:factory/.factory-version" 2>/dev/null)" || die "origin/$base has no factory installed by Bot Factory; commit and push factory/ first"
line="$(field line "$was")"; old="$(field version "$was")"
if [ -n "$old" ] && [ "$old" != "$version" ] && [ "$(printf '%s\n%s\n' "$old" "$version" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$old" ]; then
	die "origin/$base already runs $old, newer than $version; nothing changed"
fi

tmp="$(mktemp -d)"; wt="$tmp/update"
trap 'g worktree remove --force "$wt" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
g worktree add -q --detach "$wt" "$from"
FACTORY_UPDATE=1 "$here/install.sh" --line "${line:-dev}" "$wt" | sed "s#$wt#$repo#g"
for s in "$wt"/factory/bin/*.sh "$wt/factory/config.sh"; do bash -n "$s" || die "$(basename "$s") does not parse; nothing changed"; done

git -C "$wt" add -A -f factory
if git -C "$wt" diff --cached --quiet; then echo "origin/$base already has this version."; else
	git -C "$wt" commit -q -m "Update the bot factory to $version" || die "could not commit; nothing changed"
	echo "Changed: $(git -C "$wt" show --stat --format= HEAD | tail -1 | sed 's/^ *//')"
	if git -C "$wt" push -q origin "HEAD:refs/heads/$base" 2>"$tmp/push"; then
		g fetch -q origin "$base" 2>/dev/null || true
		echo "Pushed to origin/$base ($(git -C "$wt" rev-parse --short HEAD)). Runs use it from the next tick, within 5 minutes."
	else
		sed 's/^/  /' "$tmp/push"
		b="bot-factory/update-$version"
		git -C "$wt" push -q origin "HEAD:refs/heads/$b" || die "could not push; nothing changed"
		echo "origin/$base did not take the push, so the update is on the branch $b."
		# -R: in a fork, gh would otherwise open the pull request on the parent repository, publishing factory/ to someone else.
		slug="$(sed -n 's/^FACTORY_REPO="\([^"]*\)".*/\1/p' "$wt/factory/config.sh" | head -1)"
		{ [[ "$slug" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] && (cd "$wt" && gh pr create -R "$slug" --base "$base" --head "$b" --title "Update the bot factory to $version" \
			--body "Made by Bot Factory $version. It touches only factory/. Runs use it once this is merged."); } || echo "Open a pull request from $b to finish."
		exit 3
	fi
fi

# The scheduler's own pieces outside the repository, only where it is set up already.
name="$(basename "$repo") · Nhịp"
ORCA="${ORCA:-/Applications/Orca.app/Contents/Resources/bin/orca}"
if "$ORCA" automations list --json 2>/dev/null | jq -e --arg n "$name" '[.. | objects | select(.name? == $n)] | length > 0' >/dev/null 2>&1; then
	ORCA="$ORCA" "$wt/factory/bin/setup-bots.sh" || echo "The scheduler was not refreshed: run factory/bin/setup-bots.sh."
fi

# Your checkout: only a fast-forward, which git refuses when it would touch a file you changed.
if [ "$(g symbolic-ref --quiet --short HEAD || true)" = "$base" ] && g merge -q --ff-only "origin/$base" >/dev/null 2>&1; then echo "Your checkout is up to date too."
else echo "Your checkout was left as it is: git pull when you are ready."; fi

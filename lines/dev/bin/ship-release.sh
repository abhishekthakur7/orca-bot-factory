#!/usr/bin/env bash
# Releases the app to itch.io (lean flow; this project's example: Puff, a Godot app with a native macOS shell, signed,
# notarized and pushed with butler; adapt the export, packaging and smoke steps to yours): ship-release.sh <milestone|hotfix> <ref> <version>, as has-release.sh prints it.
# One release at a time (lock $STATE/release.lock; a second run prints RELEASE=wait). From origin/main in its own worktree:
# set the version in export_presets.cfg (committed on a detached release commit, so the tree is clean), production export,
# sign + notarize, tools/itch/check-mac-release.sh must pass, keep the DMG in $STATE/releases/<version>/, butler push,
# tag v<version> + GitHub release, then smoke the DMG in the QA guest (vm.sh: install, launch, sign-in window seen).
# A red smoke pushes the previous good release's DMG back to the channel, marks this one bad ($dir/bad, GitHub prerelease)
# so no later rollback goes back to it. A failure before the push writes $dir/failed: has-release.sh waits
# FACTORY_RELEASE_RETRY_H before offering it again. The smoke waits up to FACTORY_SMOKE_UP_WAIT seconds for the guest,
# reserving it ($STATE/vm/release-wants) so the checker does not take it first. Prints one line RELEASE=live|rolled-back|failed|wait|dry.
# FACTORY_RELEASE_DRY=1 stops after the packaging check (RELEASE=dry): nothing is pushed or tagged.
# Test: factory/tests/release-test.sh (every tool below can be replaced through its FACTORY_* variable).
. "$(dirname "$0")/lib.sh"
kind="${1:?kind milestone|hotfix}"; ref="${2:?milestone number or PR}"; ver="${3:?version x.y.z}"
[[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version must be x.y.z, not '$ver'"
mkdir -p "$STATE_DIR/releases" "$STATE_DIR/logs"
if [ -z "${RELEASE_LOCKED:-}" ]; then
	rc=0; RELEASE_LOCKED=1 lockf -k -t 0 "$STATE_DIR/release.lock" "$0" "$@" || rc=$?
	[ "$rc" != 75 ] || { echo "RELEASE=wait (another release holds $STATE_DIR/release.lock)"; exit 0; }
	exit "$rc"
fi
F="$(cd "$(dirname "$0")/.." && pwd -P)"
EXPORT="${FACTORY_EXPORT:-tools/dev/export-macos.sh}"; PACKAGE="${FACTORY_PACKAGE:-tools/itch/package-mac-release.sh}"
CHECK="${FACTORY_CHECK_RELEASE:-tools/itch/check-mac-release.sh}"; BUTLER="${FACTORY_BUTLER:-$HOME/.local/share/itch-butler/butler}"
HDIUTIL="${FACTORY_HDIUTIL:-hdiutil}"; VM="${FACTORY_VM:-$F/bin/vm.sh}"
TARGET="${FACTORY_ITCH_TARGET:?set FACTORY_ITCH_TARGET in config.sh}"; NOTARY="${FACTORY_NOTARY_PROFILE:-}"
KOKORO="${FACTORY_KOKORO_DIR:-$FACTORY_MAIN_CHECKOUT/models/kokoro}"
dir="$STATE_DIR/releases/$ver"; log="$dir/release.log"; wt="$STATE_DIR/release-wt"
report() { echo "$(now) ship-release $ver ($kind $ref): $*" >>"$STATE_DIR/logs/errors.log"; }
finish() { # result [note]: the one RELEASE= line, the run log, the error log for anything but live/dry
	git -C "$REPO_ROOT" worktree remove --force "$wt" >/dev/null 2>&1 || true
	rm -f "$STATE_DIR/vm/release-wants"
	case "$1" in live|dry) ;; *) report "${2:-$1}" ;; esac
	case "$1" in live) rm -f "$dir/failed" ;;
	failed) [ ! -d "$dir" ] || git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/v$ver" >/dev/null || date +%s >"$dir/failed" ;; esac
	log_run release "v$ver" "$1" 0 "${2:-}" || true
	echo "RELEASE=$1${2:+ ($2)}"; case "$1" in live|dry) exit 0 ;; *) exit 1 ;; esac
}

git -C "$REPO_ROOT" fetch -q --tags origin "$FACTORY_BASE" 2>/dev/null || true
git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/v$ver" >/dev/null && finish failed "v$ver is already tagged: released before"
# The newest release below this one that was not rolled back.
prev="$(git -C "$REPO_ROOT" tag -l 'v[0-9]*.[0-9]*.[0-9]*' | sed 's/^v//' | { cat; echo "$ver"; } | sort -uV | sed "/^$(sed 's/\./\\./g' <<<"$ver")\$/,\$d" \
	| while read -r v; do [ -e "$STATE_DIR/releases/$v/bad" ] || echo "$v"; done | tail -1 || true)"
mkdir -p "$dir"; : >"$log"; echo "$kind $ref" >"$dir/ref"
git -C "$REPO_ROOT" worktree remove --force "$wt" >/dev/null 2>&1 || true
git -C "$REPO_ROOT" worktree add -q --detach "$wt" "origin/$FACTORY_BASE" >>"$log" 2>&1 || finish failed "could not make a worktree at origin/$FACTORY_BASE"
# models/ is tracked; only its kokoro voice is not: link that folder, never models/ itself, or Kokoro drops out of the bundle.
[ ! -d "$KOKORO" ] || [ -e "$wt/models/kokoro" ] || ln -s "$KOKORO" "$wt/models/kokoro"
cfg="$wt/body/godot/export_presets.cfg"
sed -i '' -E "s/^(application\/(short_)?version=)\"[^\"]*\"/\1\"$ver\"/; s/^(application\/(file|product)_version=)\"[^\"]*\"/\1\"$ver.0\"/" "$cfg"
if ! git -C "$wt" diff --quiet; then
	git -C "$wt" -c user.name="${GIT_AUTHOR_NAME:-$(git -C "$wt" config user.name || echo 'Factory')}" \
		-c user.email="${GIT_AUTHOR_EMAIL:-$(git -C "$wt" config user.email || echo factory@example.com)}" \
		commit -qam "release $ver" >>"$log" 2>&1 || finish failed "could not commit the version"
fi
sha="$(git -C "$wt" rev-parse HEAD)"
devid="${FACTORY_DEVELOPER_ID:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
[ -n "$devid" ] || finish failed "no Developer ID Application identity in the keychain"
out="$dir/build"; rm -rf "$out"; mkdir -p "$out"
( cd "$wt" && TOBI_RELEASE_CHANNEL=production TOBI_AUTH_ENDPOINT="${FACTORY_RELEASE_AUTH_ENDPOINT:-}" TOBI_NATIVE_UI=1 \
	"$EXPORT" --channel production "$out/Puff.app" ) >>"$log" 2>&1 || finish failed "production export failed, see $log"
( cd "$wt" && TOBI_DEVELOPER_ID="$devid" TOBI_NOTARY_PROFILE="$NOTARY" "$PACKAGE" "$out/Puff.app" "$out" production ) >>"$log" 2>&1 \
	|| finish failed "packaging (sign + notarize) failed, see $log"
dmg="$(ls "$out"/Puff-"$ver"-macos-arm64.dmg 2>/dev/null | head -1 || true)"; [ -n "$dmg" ] || finish failed "no Puff-$ver-macos-arm64.dmg was made, see $log"
( cd "$wt" && "$CHECK" "$dmg" production ) >"$dir/check.txt" 2>&1 || finish failed "check-mac-release.sh failed, see $dir/check.txt"
! grep -q '^FAIL' "$dir/check.txt" || finish failed "check-mac-release.sh reported FAIL, see $dir/check.txt"
mv "$dmg" "$dir/"; dmg="$dir/$(basename "$dmg")"; rm -rf "$out"
[ -z "${FACTORY_RELEASE_DRY:-}" ] || finish dry "built and checked $dmg from ${sha:0:12}; nothing pushed or tagged"

"$BUTLER" push "$dmg" "$TARGET" --userversion "$ver" >>"$log" 2>&1 || finish failed "butler push failed, the channel keeps the build it had; see $log"
git -C "$REPO_ROOT" tag "v$ver" "$sha" && git -C "$REPO_ROOT" push -q origin "v$ver" >>"$log" 2>&1 \
	|| report "pushed to itch but the tag v$ver could not be pushed"
notes="$dir/notes.md"
{ case "$kind" in milestone) echo "Milestone #$ref." ;; hotfix) echo "Hotfix (PR #$ref)." ;; esac
	echo; [ -z "$prev" ] || git -C "$REPO_ROOT" log --first-parent --format='- %s' "v$prev..$sha" 2>/dev/null; } >"$notes"
gh release create "v$ver" "$dmg" -R "$FACTORY_REPO" --title "Puff $ver" --notes-file "$notes" >>"$log" 2>&1 || report "no GitHub release for v$ver"

# Smoke: the exact DMG on the channel, in a fresh macOS 27 guest, must reach Puff's sign-in window.
smoke=red mnt="$dir/mnt"; name=""
# (|| true inside: an exit 3 there would fire lib.sh's ERR trap in the subshell; no VM= line is the infra case.)
mkdir -p "$STATE_DIR/vm"; touch "$STATE_DIR/vm/release-wants"; upend=$(( $(date +%s) + ${FACTORY_SMOKE_UP_WAIT:-1500} ))
while :; do
	name="$({ FACTORY_VM_FOR=release "$VM" up 2>>"$log" || true; } | sed -n 's/^VM=\([^ ]*\).*/\1/p')"
	[ -z "$name" ] && [ "$(date +%s)" -lt "$upend" ] || break; sleep "${FACTORY_SMOKE_UP_POLL:-30}"
done
rm -f "$STATE_DIR/vm/release-wants"
if [ -n "$name" ]; then
	mkdir -p "$mnt"
	if "$HDIUTIL" attach -nobrowse -readonly "$dmg" -mountpoint "$mnt" >>"$log" 2>&1; then
		rc=0; "$VM" install "$name" "$mnt/Puff.app" >>"$log" 2>&1 || rc=$?
		"$HDIUTIL" detach "$mnt" >>"$log" 2>&1 || true
		if [ "$rc" = 0 ] && "$VM" launch "$name" >>"$log" 2>&1; then
			end=$(( $(date +%s) + ${FACTORY_SMOKE_SECS:-180} ))
			while [ "$(date +%s)" -lt "$end" ]; do
				rc=0; "$VM" see "$name" "Sign in" >/dev/null 2>&1 || rc=$?
				[ "$rc" != 0 ] || { smoke=green; break; }
				[ "$rc" != 3 ] || { smoke=infra; break; }; sleep 2
			done
		else smoke=infra; fi
	else smoke=infra; fi
	"$VM" down "$name" >/dev/null 2>&1 || true
else smoke=infra; fi
case "$smoke" in
green) finish live "on $TARGET, tagged v$ver, smoke green" ;;
infra) report "the QA guest could not run the smoke (vm.sh infra error, see $log): v$ver stays live unchecked"
	finish live "on $TARGET, tagged v$ver, smoke NOT run (guest down)" ;;
esac
# Red: this build is bad (never a rollback target again), then put the previous good release back on the channel.
touch "$dir/bad"; gh release edit "v$ver" -R "$FACTORY_REPO" --prerelease --title "Puff $ver (rolled back)" >>"$log" 2>&1 || true
[ -n "$prev" ] || finish failed "smoke red and there is no earlier release to go back to: v$ver stays on $TARGET"
pdmg="$(ls "$STATE_DIR/releases/$prev"/Puff-"$prev"-macos-arm64.dmg 2>/dev/null | head -1 || true)"
if [ -z "$pdmg" ]; then
	mkdir -p "$STATE_DIR/releases/$prev"
	gh release download "v$prev" -R "$FACTORY_REPO" -p "Puff-$prev-macos-arm64.dmg" -D "$STATE_DIR/releases/$prev" >>"$log" 2>&1 || true
	pdmg="$(ls "$STATE_DIR/releases/$prev"/Puff-"$prev"-macos-arm64.dmg 2>/dev/null | head -1 || true)"
fi
[ -n "$pdmg" ] || finish failed "smoke red and the DMG of v$prev was not found: v$ver stays on $TARGET"
"$BUTLER" push "$pdmg" "$TARGET" --userversion "$prev" >>"$log" 2>&1 || finish failed "smoke red and pushing v$prev back failed: v$ver stays on $TARGET"
finish rolled-back "smoke red on v$ver; v$prev is back on $TARGET"

#!/usr/bin/env bash
# Tests the lean-flow release (Task 4) with fakes for gh, butler, the export/package/check tools, hdiutil and vm.sh:
# has-release.sh finds a closed milestone with a "Version:" line or a merged hotfix not yet tagged; ship-release.sh builds,
# checks, pushes to itch, tags, smokes the DMG in the QA guest and pushes the previous build back when the smoke is red.
# Run when has-release.sh or ship-release.sh change: bash factory/tests/release-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1
src="$(cd "$(dirname "$0")/.." && pwd -P)"
export T; T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] && T="$(cd "$T" && pwd -P)" || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT # only after the check above: a failed mktemp must never make this delete the caller's folder
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
g() { git -C "$T/repo" -c user.name=t -c user.email=t@t "$@"; }

# A repo with an origin: main at v0.1.2, then one hotfix commit (PR #50).
git init -q --bare "$T/origin.git" && git init -q -b main "$T/repo" || { echo "setup failed: git init" >&2; exit 2; }
cp -R "$src" "$T/repo/factory"; mkdir -p "$T/repo/body/godot"
# The fakes made below, also in the temp config: lib.sh sources config.sh after the environment, so a plain value the owner set
# there (the real butler, the real channel) would win. Not FACTORY_SMOKE_UP_WAIT: one test sets its own on the command line.
cat >>"$T/repo/factory/config.sh" <<EOF

FACTORY_EXPORT="$T/bin/export" FACTORY_PACKAGE="$T/bin/package" FACTORY_CHECK_RELEASE="$T/bin/checkrel"
FACTORY_BUTLER="$T/bin/butler" FACTORY_HDIUTIL="$T/bin/hdiutil" FACTORY_VM="$T/bin/vm" FACTORY_ITCH_TARGET=acme/app:mac
FACTORY_DEVELOPER_ID="Developer ID Application: Test" FACTORY_RELEASE_SINCE=2026-12-07 FACTORY_SMOKE_SECS=2
FACTORY_KOKORO_DIR="$T/none" FACTORY_SMOKE_UP_POLL=1
EOF
printf 'application/short_version="0.1.2"\napplication/version="0.1.2"\napplication/file_version="0.1.2.0"\napplication/product_version="0.1.2.0"\n' >"$T/repo/body/godot/export_presets.cfg"
g add -A; g commit -qm base; g tag v0.1.2
echo fix >"$T/repo/fix.txt"; g add fix.txt; g commit -qm "Fix sign-in (#50)"; FIX="$(g rev-parse HEAD)"
g remote add origin "$T/origin.git"; g push -q origin main --tags
cd "$T/repo" && [ "$(git rev-parse --show-toplevel)" = "$T/repo" ] || { echo "setup failed: not inside the throwaway repo; nothing was written" >&2; exit 2; }
S="$T/repo/.git/factory"; mkdir -p "$S/logs"

# Fakes. Each logs its arguments; FAKE_* variables pick the failures.
mkdir -p "$T/bin"
cat >"$T/bin/export" <<'EOF'
#!/bin/bash
echo "export $* channel=$TOBI_RELEASE_CHANNEL auth=$TOBI_AUTH_ENDPOINT native=$TOBI_NATIVE_UI ver=$(grep -m1 short_version body/godot/export_presets.cfg)" >>"$T/calls.log"
out="${@: -1}"; mkdir -p "$out/Contents"
EOF
cat >"$T/bin/package" <<'EOF'
#!/bin/bash
echo "package $* id=$TOBI_DEVELOPER_ID notary=$TOBI_NOTARY_PROFILE" >>"$T/calls.log"
v="$(sed -n 's/^application\/short_version="\(.*\)"/\1/p' body/godot/export_presets.cfg)"
mkdir -p "$2"; echo "dmg $v" >"$2/Puff-$v-macos-arm64.dmg"
EOF
cat >"$T/bin/checkrel" <<'EOF'
#!/bin/bash
echo "check $*" >>"$T/calls.log"; echo "PASS  everything"; exit "${FAKE_CHECK_RC:-0}"
EOF
cat >"$T/bin/butler" <<'EOF'
#!/bin/bash
echo "butler $*" >>"$T/calls.log"; exit "${FAKE_BUTLER_RC:-0}"
EOF
cat >"$T/bin/hdiutil" <<'EOF'
#!/bin/bash
echo "hdiutil $*" >>"$T/calls.log"
case "$1" in attach) m="${@: -1}"; mkdir -p "$m/Puff.app" ;; esac
EOF
cat >"$T/bin/vm" <<'EOF'
#!/bin/bash
echo "vm $*" >>"$T/calls.log"
case "$1" in
up) echo "vm up for=${FACTORY_VM_FOR:-}" >>"$T/calls.log"; [ -z "${FAKE_VM_DOWN:-}" ] || exit 3
	b="$(cat "$T/vmbusy" 2>/dev/null || echo 0)"; [ "$b" -le 0 ] || { echo $((b - 1)) >"$T/vmbusy"; exit 3; }
	echo "VM=tart-qa27-1 IP=192.168.64.5" ;;
see) [ "${FAKE_SMOKE:-green}" = green ] ;;
esac
EOF
chmod +x "$T/bin/"*
gh() {
	echo "gh $*" >>"$T/calls.log"
	local q="." a prev=""; for a in "$@"; do [ "$prev" = --jq ] && q="$a"; prev="$a"; done
	case "$*" in
	*milestones*) jq -r "$q" "$T/milestones.json" ;;
	"pr list"*hotfix*) jq -r "$q" "$T/hotfix.json" ;;
	"release create"*) ;;
	"release download"*) return 1 ;;
	*) ;;
	esac
}
export -f gh
export FACTORY_EXPORT="$T/bin/export" FACTORY_PACKAGE="$T/bin/package" FACTORY_CHECK_RELEASE="$T/bin/checkrel" \
	FACTORY_BUTLER="$T/bin/butler" FACTORY_HDIUTIL="$T/bin/hdiutil" FACTORY_VM="$T/bin/vm" \
	FACTORY_DEVELOPER_ID="Developer ID Application: Test" FACTORY_RELEASE_SINCE=2026-12-07 FACTORY_SMOKE_SECS=2 \
	FACTORY_KOKORO_DIR="$T/none" FACTORY_SMOKE_UP_WAIT=0 FACTORY_SMOKE_UP_POLL=1
echo '[]' >"$T/milestones.json"; echo '[]' >"$T/hotfix.json"
has() { factory/bin/has-release.sh 2>/dev/null; }
rel() { factory/bin/ship-release.sh "$@" 2>>"$T/stderr.log" | grep '^RELEASE=' | cut -d' ' -f1; } # the result word, without its note
pushes() { grep -c '^butler push' "$T/calls.log"; }

# --- has-release.sh
check nothing_to_release "1 " "$(out="$(has)"; echo "$? $out")"

echo '[{"number":5,"title":"G2 · Safety","description":"Sign-in works for every buyer.\nVersion: 0.2.0","closed_at":"2026-12-08T10:00:00Z"},
       {"number":3,"title":"G1 · Old","description":"Version: 0.0.9","closed_at":"2026-11-20T10:00:00Z"}]' >"$T/milestones.json"
check milestone_closed_releases "milestone 5 0.2.0" "$(has)"
# crlf_version: a description saved from the web form with CRLF line ends still has its Version line read.
echo '[{"number":5,"title":"G2","description":"Safety.\r\nVersion: 0.2.0\r\n","closed_at":"2026-12-08T10:00:00Z"}]' >"$T/milestones.json"
check crlf_version "milestone 5 0.2.0" "$(has)"
echo '[{"number":5,"title":"G2 · Safety","description":"Sign-in works for every buyer.\nVersion: 0.2.0","closed_at":"2026-12-08T10:00:00Z"}]' >"$T/milestones.json"

g tag v0.2.0 "$FIX"; g push -q origin v0.2.0
check no_double_release "1" "$(has >/dev/null; echo $?)"
g tag -d v0.2.0 >/dev/null; g push -q origin :refs/tags/v0.2.0

echo '[{"number":6,"title":"G3 · Store","description":"No version here","closed_at":"2026-12-08T11:00:00Z"}]' >"$T/milestones.json"
has >/dev/null; rc=$?; has >/dev/null
check milestone_without_version "1 1" "$rc $(grep -c 'milestone 6.*Version' "$S/logs/errors.log" 2>/dev/null)"
echo '[]' >"$T/milestones.json"

echo "[{\"number\":50,\"mergedAt\":\"2026-12-08T09:00:00Z\",\"mergeCommit\":{\"oid\":\"$FIX\"}}]" >"$T/hotfix.json"
check hotfix_merged_releases "hotfix 50 0.1.3" "$(has)"
g tag v0.1.3 "$FIX"
check hotfix_already_tagged "1" "$(has >/dev/null; echo $?)"
g tag -d v0.1.3 >/dev/null; echo '[]' >"$T/hotfix.json"

# --- ship-release.sh
# release_lock: while another release holds the lock, this one waits (no build, no push).
lockf -k "$S/release.lock" sleep 4 & sleep 0.5; : >"$T/calls.log"
check release_lock "RELEASE=wait 0" "$(rel hotfix 50 0.1.3) $(grep -c '^export' "$T/calls.log")"
wait

# check_fail_no_upload: the packaging check fails → nothing reaches itch, no tag.
: >"$T/calls.log"
check check_fail_no_upload "RELEASE=failed 0 no" "$(FAKE_CHECK_RC=1 rel hotfix 50 0.1.3) $(pushes) $(git ls-remote --tags origin v0.1.3 | grep -q . && echo yes || echo no)"

# failed_waits: a failed release is not offered again every 5 minutes; after FACTORY_RELEASE_RETRY_H it is.
echo "[{\"number\":50,\"mergedAt\":\"2026-12-08T09:00:00Z\",\"mergeCommit\":{\"oid\":\"$FIX\"}}]" >"$T/hotfix.json"
check failed_waits "1 hotfix 50 0.1.3" "$(has >/dev/null; echo $?) $(FACTORY_RELEASE_RETRY_H=0 has)"
echo '[]' >"$T/hotfix.json"
# medic_sees_failed_release: the Medic precheck wakes for a failed release.
check medic_sees_failed_release 0 "$(factory/bin/has-medic.sh >/dev/null 2>&1; echo $?)"

# release_live: production build with the version set, signed and notarized, checked, pushed, tagged, kept, smoked.
: >"$T/calls.log"
check release_live "RELEASE=live" "$(rel hotfix 50 0.1.3)"
check live_builds_production 1 "$(grep -c 'export .*channel=production auth=https://auth.example.com native=1 ver=application/short_version="0.1.3"' "$T/calls.log")"
check live_signs "1" "$(grep -c 'package .* production id=Developer ID Application: Test notary=app-notary' "$T/calls.log")"
check live_pushes_version 1 "$(grep -c "^butler push .*Puff-0.1.3-macos-arm64.dmg acme/app:mac --userversion 0.1.3" "$T/calls.log")"
check live_tags_origin yes "$(git ls-remote --tags origin v0.1.3 | grep -q . && echo yes || echo no)"
check live_github_release 1 "$(grep -c '^gh release create v0.1.3 ' "$T/calls.log")"
check live_keeps_dmg yes "$([ -f "$S/releases/0.1.3/Puff-0.1.3-macos-arm64.dmg" ] && echo yes || echo no)"
check live_smoke_in_vm "1 1" "$(grep -c '^vm install tart-qa27-1 ' "$T/calls.log") $(grep -c '^vm down tart-qa27-1' "$T/calls.log")"

# milestone_version_taken: a milestone whose version a hotfix already took is not released and is reported once;
# so is one whose version is below the last release (versions only rise).
echo '[{"number":8,"title":"G4","description":"Version: 0.1.3","closed_at":"2026-12-08T12:00:00Z"},
       {"number":9,"title":"G5","description":"Version: 0.0.5","closed_at":"2026-12-08T13:00:00Z"}]' >"$T/milestones.json"
has >/dev/null; rc=$?; has >/dev/null
check milestone_version_taken "1 1 1" "$rc $(grep -c 'milestone 8 .*0.1.3' "$S/logs/errors.log") $(grep -c 'milestone 9 .*0.0.5' "$S/logs/errors.log")"
echo '[]' >"$T/milestones.json"

# no_double_release in ship-release: the tag exists → nothing is built or pushed.
: >"$T/calls.log"
check ship_refuses_tagged "RELEASE=failed 0" "$(rel hotfix 50 0.1.3) $(pushes)"

# smoke_waits_for_guest: the guest is busy (a checker) for two tries: the release waits for it, reserved, and smokes.
echo 2 >"$T/vmbusy"; : >"$T/calls.log"
check smoke_waits_for_guest "RELEASE=live 3 green" "$(FACTORY_SMOKE_UP_WAIT=20 rel hotfix 52 0.1.4) $(grep -c '^vm up for=release' "$T/calls.log") $(grep -o 'smoke green' "$S/logs/../runs.jsonl" 2>/dev/null | tail -1 | cut -d' ' -f2)"
check reservation_cleared no "$([ -e "$S/vm/release-wants" ] && echo yes || echo no)"

# smoke_fail_rolls_back: the new build does not reach sign-in in the guest → the previous DMG goes back to the channel.
: >"$T/calls.log"
check smoke_fail_rolls_back "RELEASE=rolled-back 2" "$(FAKE_SMOKE=red rel milestone 5 0.2.0) $(pushes)"
check rollback_pushes_previous 1 "$(grep -c "^butler push $S/releases/0.1.4/Puff-0.1.4-macos-arm64.dmg acme/app:mac --userversion 0.1.4" "$T/calls.log")"
check rollback_marks_prerelease 1 "$(grep -c '^gh release edit v0.2.0 .*--prerelease' "$T/calls.log")"
# rollback_skips_bad: the next red release goes back to the last good build, never to the rolled-back 0.2.0.
: >"$T/calls.log"
check rollback_skips_bad "RELEASE=rolled-back 1" "$(FAKE_SMOKE=red rel hotfix 53 0.2.1) $(grep -c "^butler push $S/releases/0.1.4/.* --userversion 0.1.4" "$T/calls.log")"

# smoke_infra: the guest does not boot → no rollback (the build is not known bad), reported.
: >"$T/calls.log"; before="$(wc -l <"$S/logs/errors.log" 2>/dev/null || echo 0)"
check smoke_infra_keeps_live "RELEASE=live 1" "$(FAKE_VM_DOWN=1 rel milestone 7 0.3.0) $(pushes)"
check smoke_infra_reported 1 "$(( $(wc -l <"$S/logs/errors.log") - before ))"

# first_release_no_rollback: nothing older to go back to → failed, the one push stays, reported.
for t in $(git tag -l 'v*'); do g tag -d "$t" >/dev/null; g push -q origin ":refs/tags/$t"; done; rm -rf "$S/releases"
: >"$T/calls.log"
check first_release_no_rollback "RELEASE=failed 1" "$(FAKE_SMOKE=red rel milestone 5 0.2.0) $(pushes)"

# dry run: stops after the packaging check, before any push or tag.
: >"$T/calls.log"
check dry_run_stops "RELEASE=dry 0 1" "$(FACTORY_RELEASE_DRY=1 rel hotfix 0 0.9.9) $(pushes) $(grep -c '^check ' "$T/calls.log")"

[ "$fails" -eq 0 ] && echo "release-test: all ok" || { echo "release-test: $fails failed"; cat "$T/stderr.log" | tail -5; exit 1; }

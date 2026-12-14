#!/usr/bin/env bash
# Prepares and checks the macOS 27 QA image (default tart-qa27) that factory/bin/vm.sh clones (this project's example: Puff,
# which keeps a whisper model in its Application Support folder; adapt the app's needs to yours).
# Run with the image itself booted (tart run tart-qa27), never a clone:
#   factory/vm/build-image.sh provision   the scriptable parts, idempotent: BlackHole 2ch as default input and output,
#                                         the whisper model, no Puff and no Puff data left in the image
#   factory/vm/build-image.sh check       every image need; exit 0 when all hold, 1 and the missing ones listed
# Then shut the guest down (ssh ... sudo shutdown -h now) so clones start from a clean disk.
#
# One time, by hand, in the guest window (macOS asks for the guest password; the owner types it, SIP stays on):
#   1. Create the image: tart create --from-ipsw latest --disk-size 60 tart-qa27; Setup Assistant: user "admin",
#      no Apple Account, Location/analytics/Siri/Screen Time off, FileVault off.
#   2. In the guest Terminal: SSH key from $STATE_DIR/vm/id_ed25519.pub into ~/.ssh/authorized_keys,
#      "admin ALL=(ALL) NOPASSWD: ALL" in /etc/sudoers.d/admin, Remote Login on.
#   3. Users & Groups > Automatically log in as: admin.
#   4. Allow sshd-keygen-wrapper: Automation (System Events; the first osascript asks), Privacy & Security >
#      Device Control and Data Access, and Screen & System Audio Recording (+, /usr/libexec/sshd-keygen-wrapper).
# Puff's own permissions (microphone, …) are asked by Puff in each clone and do not block the scenarios run so far.
. "$(dirname "$0")/../bin/lib.sh"
IMAGE="${FACTORY_VM_IMAGE:-tart-qa27}"; KEY="${FACTORY_VM_KEY:-$STATE_DIR/vm/id_ed25519}"
DATA="${FACTORY_VM_APP_DATA:-App}"   # the app's folder in ~/Library/Application Support
PROC="${FACTORY_VM_PROCESSES:-App}"; PROC="${PROC%% *}"
WHISPER="${FACTORY_VM_WHISPER:-$HOME/Library/Application Support/$DATA/models/ggml-base.bin}"
BH_URL="https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg"
BH_SHA="57b540f27a3e29c37e310e01bee0fdfab76733087e47f997ef9dccf851400dcf" # Homebrew cask blackhole-2ch 0.7.1
CACHE="$STATE_DIR/vm/cache"; mkdir -p "$CACHE"
ip="$(tart ip "$IMAGE" 2>/dev/null)" || die "$IMAGE is not running (tart run $IMAGE)"
g() { ssh -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o BatchMode=yes \
	-o ConnectTimeout=10 "admin@$ip" "$@"; }
APPDATA="~/Library/Application\\ Support/$DATA"

case "${1:-}" in
provision)
	if ! g 'system_profiler SPAudioDataType' </dev/null | grep -q 'BlackHole 2ch:'; then
		pkg="$CACHE/BlackHole2ch-0.7.1.pkg"
		[ -f "$pkg" ] || curl -fsSL -o "$pkg" "$BH_URL" || die "could not download BlackHole"
		[ "$(shasum -a 256 "$pkg" | cut -d' ' -f1)" = "$BH_SHA" ] || { rm -f "$pkg"; die "BlackHole package hash differs"; }
		g 'cat > /tmp/bh.pkg && sudo installer -pkg /tmp/bh.pkg -target / && rm /tmp/bh.pkg && sudo killall coreaudiod' <"$pkg" \
			|| die "BlackHole install failed"
		sleep 4
	fi
	if ! g 'test -x /usr/local/bin/audio-default' </dev/null; then
		swiftc -O -o "$CACHE/audio-default" "$(dirname "$0")/audio-default.swift" || die "could not build audio-default"
		g 'cat > /tmp/ad && chmod +x /tmp/ad && sudo mkdir -p /usr/local/bin && sudo mv /tmp/ad /usr/local/bin/audio-default' \
			<"$CACHE/audio-default" || die "could not copy audio-default"
	fi
	g 'sudo launchctl asuser $(id -u) sudo -u admin /usr/local/bin/audio-default "BlackHole 2ch"' </dev/null || die "BlackHole is not the default"
	if ! g "test -s $APPDATA/models/ggml-base.bin" </dev/null; then
		[ -s "$WHISPER" ] || die "no whisper model at $WHISPER (FACTORY_VM_WHISPER)"
		g "mkdir -p $APPDATA/models && cat > $APPDATA/models/ggml-base.bin" <"$WHISPER" || die "could not copy the whisper model"
	fi
	g "pkill -x $PROC; sudo rm -rf /Applications/Puff.app; cd $APPDATA && for f in *; do [ \"\$f\" = models ] || rm -rf \"\$f\"; done; rm -f /tmp/puff.log /tmp/vm-shot.png /tmp/say.wav" </dev/null
	echo "provisioned $IMAGE" ;;
check)
	missing=0
	need() { if eval "$2" >/dev/null 2>&1; then echo "ok   $1"; else echo "MISS $1"; missing=$((missing+1)); fi; }
	need "ssh key login + passwordless sudo" "g 'sudo -n true' </dev/null"
	need "auto-login as admin" "g 'defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser' </dev/null | grep -qx admin"
	need "accessibility over ssh" "g 'osascript -e \"tell application \\\"System Events\\\" to count processes\"' </dev/null"
	need "screenshot over ssh" "g 'screencapture -x /tmp/c.png && test -s /tmp/c.png && rm /tmp/c.png' </dev/null"
	need "BlackHole 2ch default input" "g 'system_profiler SPAudioDataType' </dev/null | grep -A4 'BlackHole 2ch:' | grep -q 'Default Input Device: Yes'"
	need "whisper model" "g \"test -s $APPDATA/models/ggml-base.bin\" </dev/null"
	need "no Puff in the image" "g 'test ! -e /Applications/Puff.app' </dev/null"
	[ "$missing" -eq 0 ] && echo "image ok" || { echo "$missing missing"; exit 1; } ;;
*) die "usage: build-image.sh provision|check" ;;
esac

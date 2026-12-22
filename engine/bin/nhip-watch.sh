#!/usr/bin/env bash
# Precheck of the Orca automation "Watch: <project> Nhịp switched off". If Nhịp's own automation is switched off or removed, the
# factory stops silently, so this one looks from outside, every 30 minutes, 8-22h.
# Exit 0 = start the run (say the alarm once); exit 1 = skip (healthy, or already alarmed). Costs no model tokens while Nhịp is on.
# setup-bots.sh installs a copy at $HOME/.orca/factory-watch/<project>/ (outside the checkout, so a rewrite of it cannot silence the watch).
# State (this script is the only writer): $WATCH_DIR/nhip.state, lines first_seen / last_run / alarmed; deleted when Nhịp is enabled.
# Env: NHIP_NAME (the automation's name, required), WATCH_DIR, ORCA (orca command). The facts for the run are printed to stdout.
set -uo pipefail
ORCA="${ORCA:-${ORCA_CLI_COMMAND:-orca}}"
dir="${WATCH_DIR:-$HOME/.orca/factory-watch}"
name="${NHIP_NAME:?the name of the Nhịp automation}"
state="$dir/nhip.state"
now() { date -u +%FT%TZ; }

say_unreadable() { echo "WATCH_ERROR: could not read the Orca automations ($1); Nhịp's state is unknown"; exit 0; }

list="$("$ORCA" automations list --json 2>/dev/null)" || say_unreadable "list failed"
row="$(jq -c --arg n "$name" '[.result.automations[]|select(.name==$n)]|first // "none"' <<<"$list" 2>/dev/null)" || say_unreadable "unreadable answer"
[ -n "$row" ] || say_unreadable "unreadable answer"

if [ "$row" != '"none"' ] && [ "$(jq -r '.enabled' <<<"$row")" = "true" ]; then
	rm -f "$state"; exit 1
fi

mkdir -p "$dir"
if [ -f "$state" ] && grep -q '^alarmed=' "$state"; then exit 1; fi

if [ "$row" = '"none"' ]; then what="missing (deleted or renamed)"; else what="disabled"; fi
last="unknown"
if [ "$row" != '"none"' ]; then
	id="$(jq -r '.id' <<<"$row")"
	ms="$("$ORCA" automations runs --id "$id" --limit 1 --json 2>/dev/null | jq -r '.result.runs[0].scheduledFor // empty' 2>/dev/null)"
	[ -n "$ms" ] && last="$(date -u -r "$((ms/1000))" +%FT%TZ)"
fi

if [ ! -f "$state" ]; then
	printf 'first_seen=%s\nlast_run=%s\n' "$(now)" "$last" >"$state"; exit 1
fi
printf 'alarmed=%s\n' "$(now)" >>"$state"
echo "ALARM: automation \"$name\" is $what"
echo "last_run=$(grep '^last_run=' "$state" | cut -d= -f2-)"
echo "first_seen_off=$(grep '^first_seen=' "$state" | cut -d= -f2-) (upper bound: the switch-off was at or before this)"
exit 0

#!/usr/bin/env bash
# Tests factory/bin/nhip-watch.sh with a fake orca. Run when it changes: bash factory/tests/nhip-watch-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
export NHIP_NAME="app · Nhịp" WATCH_DIR="$tmp/w" FIX="$tmp/list.json"
cat >"$tmp/orca" <<'F'
#!/usr/bin/env bash
case "$2" in
list) [ -f "$FIX.fail" ] && exit 1; cat "$FIX" ;;
runs) echo '{"result":{"runs":[{"scheduledFor":1797321300000}]}}' ;;
esac
F
chmod +x "$tmp/orca"; export ORCA="$tmp/orca"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
w() { bash "$src/bin/nhip-watch.sh" >"$tmp/out" 2>&1; echo $?; }
set_list() { printf '{"result":{"automations":[%s]}}' "$1" >"$FIX"; }
on='{"id":"x","name":"app · Nhịp","enabled":true}'
off='{"id":"x","name":"app · Nhịp","enabled":false}'
other='{"id":"y","name":"other · Nhịp","enabled":false}'

set_list "$on,$other"; check "enabled: quiet" 1 "$(w)"; [ ! -e "$WATCH_DIR/nhip.state" ]; check "enabled: no state" 0 $?
set_list "$off,$other"; check "off 1st look: quiet, state written" 1 "$(w)"
check "state has first_seen" 1 "$(grep -c '^first_seen=' "$WATCH_DIR/nhip.state")"
check "off 2nd look: alarm" 0 "$(w)"
grep -q 'disabled' "$tmp/out"; check "alarm says disabled" 0 $?
grep -q 'last_run=2026-12-1' "$tmp/out"; check "alarm has last run" 0 $?
check "off 3rd look: once only" 1 "$(w)"
set_list "$on"; check "re-enabled: quiet" 1 "$(w)"; [ ! -e "$WATCH_DIR/nhip.state" ]; check "re-enabled: state cleared" 0 $?
set_list "$off"; check "new outage 1st look: quiet" 1 "$(w)"
check "new outage 2nd look: alarm again" 0 "$(w)"
rm -rf "$WATCH_DIR"; set_list "$other"; check "missing 1st look: quiet" 1 "$(w)"
check "missing 2nd look: alarm" 0 "$(w)"; grep -q 'missing' "$tmp/out"; check "alarm says missing" 0 $?
rm -rf "$WATCH_DIR"; touch "$FIX.fail"; check "orca fails: speaks" 0 "$(w)"; grep -q WATCH_ERROR "$tmp/out"; check "says could not check" 0 $?
rm -f "$FIX.fail"; echo 'garbage' >"$FIX"; check "unreadable json: speaks" 0 "$(w)"

# setup-bots.sh installs the copy and one automation, updates it on a rerun, and the stations mode removes it.
cp -R "$src" "$tmp/factory"; git init -q "$tmp/app"; mv "$tmp/factory" "$tmp/app/factory"; app="$(cd "$tmp/app" && pwd -P)"
printf '#!/usr/bin/env bash\nexit 0\n' | tee "$app/factory/bin/tick.sh" >"$app/factory/bin/nhip.sh"
sed -i.bak -E "s#^FACTORY_MAIN_CHECKOUT=.*#FACTORY_MAIN_CHECKOUT=\"$app\"#" "$app/factory/config.sh"
cat >"$tmp/orca" <<'F'
#!/usr/bin/env bash
case "$2" in list) cat "$FIX" ;; *) printf '%s\n' "$(printf '%s ' "$@" | tr '\n' ' ')" >>"$CALLS" ;; esac
F
export CALLS="$tmp/calls"
sb() { : >"$CALLS"; HOME="$tmp/home" "$@" bash "$app/factory/bin/setup-bots.sh" >"$tmp/out" 2>&1; echo $?; }
set_list ""; check "setup: runs" 0 "$(sb env)"
check "setup: creates the watch once" 1 "$(grep -c -- '^automations create.*Watch: app Nhịp switched off' "$CALLS")"
cmp -s "$app/factory/bin/nhip-watch.sh" "$tmp/home/.orca/factory-watch/app/nhip-watch.sh"; check "setup: copy installed" 0 $?
pre="$(sed -n 's/.*Watch: app Nhịp switched off.*--precheck \(.*\) --precheck-timeout.*/\1/p' "$CALLS")"
set_list "$on"; HOME="$tmp/home" bash -c "$pre" >/dev/null 2>&1; check "setup: installed precheck is quiet while Nhịp is on" 1 $?
set_list "$off"; HOME="$tmp/home" bash -c "$pre" >/dev/null 2>&1; HOME="$tmp/home" bash -c "$pre" >"$tmp/out" 2>&1; check "setup: installed precheck alarms" 0 $?
grep -q 'ALARM: automation "app · Nhịp" is disabled' "$tmp/out"; check "setup: names this project" 0 $?
set_list '{"id":"w1","name":"Watch: app Nhịp switched off","enabled":true}'; sb env >/dev/null
check "rerun: edits it" 1 "$(grep -c '^automations edit w1 ' "$CALLS")"; check "rerun: no second one" 0 "$(grep -c 'create.*Watch:' "$CALLS")"
sb env FACTORY_SCHEDULER=stations >/dev/null; check "stations mode: removes it" 1 "$(grep -c '^automations remove --id w1 ' "$CALLS")"
# The agent and model of the two alarm automations (FACTORY_ALARM_AGENT/MODEL): claude sonnet by default, checked before Orca is touched.
alarms() { grep -c -- "--agent $1 --model $2 --effort low" "$CALLS"; }
set_list ""; sb env >/dev/null; check "alarm agent: claude sonnet by default" 2 "$(alarms claude sonnet)"
check "alarm agent: cursor auto" "0 2" "$(sb env FACTORY_ALARM_AGENT=cursor FACTORY_ALARM_MODEL=auto) $(alarms cursor auto)"
set_list '{"id":"n1","name":"app · Nhịp"},{"id":"w1","name":"Watch: app Nhịp switched off"}'
check "alarm agent: a rerun moves both" "0 2 2" "$(sb env FACTORY_ALARM_AGENT=cursor FACTORY_ALARM_MODEL=auto) $(alarms cursor auto) $(grep -c '^automations edit [nw]1 ' "$CALLS")"
check "alarm agent: a Claude model on another agent warns" "0 1" "$(sb env FACTORY_ALARM_AGENT=cursor) $(grep -c 'warning: FACTORY_ALARM_AGENT is cursor' "$tmp/out")"
check "alarm agent: unknown agent refused, Orca untouched" "1 0" "$(sb env FACTORY_ALARM_AGENT=agent) $(wc -l <"$CALLS" | tr -d ' ')"
for m in 'auto; id' '--help' $'auto\nx' 'a b'; do
	check "alarm model refused: $(tr '\n' ' ' <<<"$m")" "1 0" "$(sb env FACTORY_ALARM_AGENT=cursor FACTORY_ALARM_MODEL="$m") $(wc -l <"$CALLS" | tr -d ' ')"
done
# stations mode: a cursor link is its own automation on agent cursor, behind lane.sh.
printf 'x\tDinesh\tX\topus:opus,cursor:auto\tlow\t*/5 * * * *\t10\thas-work.sh opus\tbuilder-opus\t-\n' >"$app/factory/stations.tsv"
set_list ""; sb env FACTORY_SCHEDULER=stations >/dev/null
check "stations mode: cursor fallback automation" 1 "$(grep -c -- '--name app · X (Cursor fallback) --agent cursor --model auto .*lane.sh opus,cursor cursor ' "$CALLS")"
[ "$fails" -eq 0 ] && echo "all ok" || { echo "$fails failed"; exit 1; }

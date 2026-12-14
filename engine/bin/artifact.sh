#!/usr/bin/env bash
# The artifact store (standard bot-artifacts/1, spec in the Bot Metrics plugin repo): one place for what the bots make.
#   artifact.sh add [--kind k] [--title t] [--issue n] [--pr n] [--note s] [--bot B] [--station S] <file|url>
# Prints the new id. Files are copied to $STATE/artifacts/files/<day>/<id>-<name>; every add is one line appended to
# $STATE/artifacts/index.jsonl (one >> write of one line, so bots adding at the same time never clash). The owner deletes in Bot Metrics.
# Exit 2: a missing file, a file over the limit (2 GB; FACTORY_ARTIFACT_MAX bytes overrides), a bad kind.
. "$(dirname "$0")/lib.sh"
KINDS=" build design media doc page link "
usage() { echo "usage: artifact.sh add [--kind k] [--title t] [--issue n] [--pr n] [--note s] [--bot B] [--station S] <file|url>" >&2; exit 2; }
[ "${1:-}" = add ] || usage; shift
kind="" title="" issue="" pr="" note="" bot="" station="" what=""
while [ $# -gt 0 ]; do
	case "$1" in
		--kind) kind="${2:?}"; shift 2 ;; --title) title="${2?}"; shift 2 ;; --issue) issue="${2:?}"; shift 2 ;;
		--pr) pr="${2:?}"; shift 2 ;; --note) note="${2?}"; shift 2 ;; --bot) bot="${2:?}"; shift 2 ;;
		--station) station="${2:?}"; shift 2 ;; --) shift; what="${1:-}"; break ;; -*) usage ;; *) what="$1"; shift ;;
	esac
done
[ -n "$what" ] || usage
[ -z "$kind" ] || case "$KINDS" in *" $kind "*) ;; *) echo "factory: unknown kind '$kind' (one of:$KINDS)" >&2; exit 2 ;; esac
for v in "$issue" "$pr"; do [ -z "$v" ] || [[ "$v" =~ ^[0-9]+$ ]] || { echo "factory: issue and pr are numbers" >&2; exit 2; }; done

# Who made it: a bot worktree is named bot-<role>-<YYYYMMDDTHHMMSS>-…; the bot is the "· bot <Name>" of roles/<role>.md,
# else the bot column of the stations.tsv row whose key or section is that name.
if [ -z "$station" ]; then
	ws="$(basename "$REPO_ROOT")"
	# The worktree the caller stands in wins: bots often run another checkout's copy (factory-live, $STATE/bin) from their own.
	here="$(git rev-parse --show-toplevel 2>/dev/null || true)"
	if [ -n "$here" ] && [ "$(git -C "$here" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$COMMON_DIR" ]; then
		case "$(basename "$here")" in bot-*) ws="$(basename "$here")" ;; esac
	fi
	case "$ws" in bot-*) station="$(sed -E 's/^bot-//; s/-[0-9]{8}T[0-9]{6}-.*$//' <<<"$ws")" ;; *) station=owner ;; esac
fi
if [ -z "$bot" ]; then
	[ ! -f "$FACTORY_DIR/roles/$station.md" ] || bot="$(head -1 "$FACTORY_DIR/roles/$station.md" | sed -nE 's/.*· bot ([^(]*[^ (]).*/\1/p')"
	[ -n "$bot" ] || bot="$(awk -F'\t' -v k="$station" '!/^#/ && ($1 == k || $9 == k) { print $2; exit }' "$FACTORY_DIR/stations.tsv" 2>/dev/null)"
	[ -n "$bot" ] || bot=owner
fi

A="$STATE_DIR/artifacts"; mkdir -p "$A"
day="$(date +%Y-%m-%d)"
id="$(date -u +%Y%m%dT%H%M%S)-$(od -An -N4 -tx4 /dev/urandom | tr -d ' \n')"
path="" url="" size=0 mime=""
case "$what" in
	http://*|https://*)
		url="$what"
		if [ -z "$kind" ]; then case "$url" in https://claude.ai/design*|https://*.claude.ai/design*) kind=design ;; *) kind=link ;; esac; fi
		[ -n "$title" ] || title="$(sed -E 's#^https?://##; s#[?#].*$##; s#/$##' <<<"$url")" ;;
	*)
		[ -f "$what" ] || { echo "factory: no such file: $what" >&2; exit 2; }
		size="$(stat -f %z "$what" 2>/dev/null || stat -c %s "$what")"
		max="${FACTORY_ARTIFACT_MAX:-2147483648}"
		[ "$size" -le "$max" ] || { echo "factory: $what is $size bytes, over the $max byte limit; not stored" >&2; exit 2; }
		name="$(basename "$what")"; ext="$(tr '[:upper:]' '[:lower:]' <<<"${name##*.}")"
		[ "$ext" != "$name" ] || ext=""
		case "$ext" in
			dmg|zip|pkg) k=build; mime="application/octet-stream" ;;
			png) k=media; mime=image/png ;; jpg|jpeg) k=media; mime=image/jpeg ;; gif) k=media; mime=image/gif ;;
			webp) k=media; mime=image/webp ;; svg) k=media; mime=image/svg+xml ;;
			mp4|m4v) k=media; mime=video/mp4 ;; mov) k=media; mime=video/quicktime ;; webm) k=media; mime=video/webm ;;
			md) k=doc; mime=text/markdown ;; txt|log) k=doc; mime=text/plain ;; pdf) k=doc; mime=application/pdf ;;
			html|htm) k=page; mime=text/html ;; *) k=doc; mime="application/octet-stream" ;;
		esac
		[ -n "$kind" ] || kind="$k"
		[ -n "$title" ] || { title="${name%.*}"; [ -n "$title" ] || title="$name"; }
		path="files/$day/$id-$name"
		mkdir -p "$A/files/$day"
		cp "$what" "$A/$path" ;;
esac

line="$(jq -cn --arg id "$id" --arg t "$(now)" --arg k "$kind" --arg ti "$title" --arg b "$bot" --arg s "$station" \
	--arg i "$issue" --arg p "$pr" --arg pa "$path" --arg u "$url" --arg sz "$size" --arg mi "$mime" --arg no "$note" \
	'def cap(n): if length > n then .[:n-1] + "…" else . end;
	{schema:"bot-artifacts/1",op:"add",id:$id,time:$t,kind:$k,title:($ti|cap(200)),bot:$b,station:$s}
	+ (if $i == "" then {} else {issue:($i|tonumber)} end) + (if $p == "" then {} else {pr:($p|tonumber)} end)
	+ (if $pa == "" then {url:$u} else {path:$pa,size:($sz|tonumber),mime:$mi} end) + (if $no == "" then {} else {note:($no|cap(1000))} end)')"
# Title and note are capped above, so the line is one small write. A last line cut short (no newline) gets one first.
lead=""; [ ! -s "$A/index.jsonl" ] || [ -z "$(tail -c1 "$A/index.jsonl")" ] || lead=$'\n'
printf '%s%s\n' "$lead" "$line" >> "$A/index.jsonl"
echo "$id"

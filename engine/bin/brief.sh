#!/usr/bin/env bash
# Prints exactly what a station run needs to read, instead of the whole PLAYBOOK.md (re-read on every model call):
# RUN.md (+ the line's RUN-line.md), config.sh, the role notes, and the station's PLAYBOOK sections.
# Which sections, and whether AGENTS.md is printed, comes from the line's factory/brief.tsv:
#   <station glob><TAB><regex of "## " headings><TAB><1 = print AGENTS.md, 0 = not>[<TAB><regex of AGENTS.md "## " headings to leave out>]
# (first matching row wins; the 4th column defaults to FACTORY_BRIEF_AGENTS_SKIP, else nothing is left out).
# Usage: brief.sh <station>   (run inside the run's worktree)
set -euo pipefail
st="${1:?station}"
F="$(cd "$(dirname "$0")/.." && pwd -P)"; R="$(cd "$F/.." && pwd -P)"
S="$(git -C "$R" rev-parse --path-format=absolute --git-common-dir)/factory"
# Launchers that run scripts as they are on origin/<base> (outside every worktree): refresh them every run.
[ ! -f "$F/bin/ledger.sh" ] || bash "$F/bin/ledger.sh" install || echo "factory: warning: could not install the bookkeeping launchers in $S/bin" >&2
[ ! -f "$F/bin/nhip.sh" ] || bash "$F/bin/nhip.sh" install || echo "factory: warning: could not install Nhịp's launcher $S/bin/nhip.sh" >&2
sec() { # print every "## …" section of the PLAYBOOK whose heading matches the regex
	awk -v re="$1" '/^## /{p = ($0 ~ re)} p' "$F/PLAYBOOK.md"
}
heads='^## Stages'; agents=1; skip=""
if [ -f "$F/brief.tsv" ]; then
	while IFS=$'\t' read -r glob re ag sk; do
		case "$glob" in '' | '#'*) continue ;; esac
		# shellcheck disable=SC2254
		case "$st" in $glob) heads="$re"; agents="${ag:-1}"; skip="${sk:-}"; break ;; esac
	done <"$F/brief.tsv"
fi
skip="${skip:-${FACTORY_BRIEF_AGENTS_SKIP:-}}"
agents_md() { # AGENTS.md without the skipped sections, then the headings left out so the run can read one when needed
	if [ -z "$skip" ]; then cat "$R/AGENTS.md"; return; fi
	awk -v re="$skip" '/^## /{p = ($0 !~ re)} p' "$R/AGENTS.md"
	echo; echo "(Left out of AGENTS.md for this station, read the section there only if the job needs it:"
	grep -E "$skip" "$R/AGENTS.md" | sed 's/^## /  /'
	echo ")"
}
config_sh() { # config.sh values without the comments; the Improver edits the file, so it gets it whole
	if [ "$st" = improver ]; then cat "$F/config.sh"; else grep -v '^#' "$F/config.sh" | sed -E 's/[[:space:]]+#.*$//'; fi
}
# The launchers installed above: the run calls these as $S/bin/<script> (main's copy, whatever branch is checked out).
linked="$(find "$S/bin" -maxdepth 1 -type l -name '*.sh' 2>/dev/null | sed 's#.*/##' | sort | tr '\n' ' ' | sed 's/ $//' | sed 's/ /, /g' || true)"
if [ -n "$linked" ]; then echo "STATE=$S (call $linked as $S/bin/<script>)"; else echo "STATE=$S"; fi; echo
echo "===== factory/RUN.md"; cat "$F/RUN.md"
[ -f "$F/RUN-line.md" ] && { echo; echo "===== factory/RUN-line.md"; cat "$F/RUN-line.md"; }
echo; echo "===== factory/config.sh"; config_sh
[ -f "$F/roles/$st.md" ] && { echo; echo "===== factory/roles/$st.md"; cat "$F/roles/$st.md"; }
echo; echo "===== factory/PLAYBOOK.md (only the sections of station $st)"; sec "$heads"
if [ "$agents" = 1 ] && [ -f "$R/AGENTS.md" ]; then echo; echo "===== AGENTS.md"; agents_md
elif [ "$agents" = 1 ]; then echo; echo "(No AGENTS.md at the repo root.)"
else echo; echo "(This station does not change code, so AGENTS.md is not printed; read $R/AGENTS.md if needed.)"; fi
echo; echo "(Team rules and the other sections: factory/PLAYBOOK.md. Read more only when a section above points there.)"

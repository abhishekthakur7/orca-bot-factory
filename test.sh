#!/usr/bin/env bash
# Installs each line into a throwaway repo and runs every engine and line test there.
#   ./test.sh [line...]   (default: every line in lines/)
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd -P)"
export FACTORY_SRC="$here" # cursor-rules-test.sh checks a file that is not installed
lines=("$@"); [ ${#lines[@]} -gt 0 ] || for d in "$here"/lines/*/; do lines+=("$(basename "$d")"); done
fail=0
for line in "${lines[@]}"; do
	tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; } # never git init or rm -rf with an empty path
	git -C "$tmp" init -q || { echo "setup failed: git init" >&2; exit 2; }
	"$here/install.sh" --line "$line" "$tmp" >/dev/null || { echo "FAIL install $line"; fail=1; continue; }
	for t in "$tmp"/factory/tests/*-test.sh "$tmp"/factory/tests/*_test.py; do
		[ -f "$t" ] || continue
		case "$t" in *.py) run=(python3 -m unittest "$(basename "$t" .py)") ;; *) run=(bash "$t") ;; esac
		if (cd "$(dirname "$t")" && "${run[@]}") >"$tmp/out" 2>&1; then echo "ok   $line/$(basename "$t")"
		else echo "FAIL $line/$(basename "$t")"; tail -5 "$tmp/out" | sed 's/^/     /'; fail=1; fi
	done
	rm -rf "$tmp"
done
exit "$fail"

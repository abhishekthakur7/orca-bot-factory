#!/usr/bin/env bash
# Gives a new run's worktree its build folder: makes <worktree>/<FACTORY_SHARED_TARGET> (e.g. target/ for Rust) a symlink to a
# free slot of the factory's one shared build pool, <repo>-wt/.targets/pool.<n>. Called by bot-workspace.sh under the pool lock (.targets/.pool.lock),
# so two runs never pick at the same time. Usage: build-slot.sh <worktree>
#
# One pool for every station (2026-12-07): a run takes
# the free slot used most recently, whichever station built in it, so builds are shared instead of one folder per station.
# A slot belongs to the worktree whose target/ points at it for that worktree's whole life: two live runs never build in
# one folder (#192: cargo does not rebuild an older checkout after a newer one built there, so a run ran the other run's code).
# .gitignore must list `/<name>` (no trailing /), so the symlink does not make the worktree dirty.
. "$(dirname "$0")/lib.sh"
wt="${1:?worktree}"
name="${FACTORY_SHARED_TARGET:-target}"
targets="${FACTORY_MAIN_CHECKOUT}-wt/.targets"
mkdir -p "$targets"

# Lean builds for a Rust project (a Cargo.toml at the root; measured 2026-12-07: a fresh debug build 7.7G → 4.8G, 115 s → 80 s):
# cargo reads this file for every worktree under <repo>-wt. Third-party crates without debug info, ours with file:line only, no incremental data.
# A file there without the marker line is someone's own and is left alone.
cfg="${FACTORY_MAIN_CHECKOUT}-wt/.cargo/config.toml"
marker="# factory lean build (factory/bin/build-slot.sh)"
want="$marker: written on every run, edits are overwritten; delete the marker line to keep your own.
[build]
incremental = false

[profile.dev]
debug = \"line-tables-only\"

[profile.dev.package.\"*\"]
debug = false"
if [ -f "$FACTORY_MAIN_CHECKOUT/Cargo.toml" ] && { [ ! -e "$cfg" ] || { head -1 "$cfg" | grep -qF "$marker" && [ "$(cat "$cfg")" != "$want" ]; }; }; then
	mkdir -p "$(dirname "$cfg")" && printf '%s\n' "$want" >"$cfg"
fi

used="$(for l in "${FACTORY_MAIN_CHECKOUT}"-wt/*/"$name"; do if [ -L "$l" ]; then readlink "$l"; fi; done)"
held() { grep -qxF "$1" <<<"$used"; }

# The per-station folders of the old scheme (<station>, <station>.<n>) go once no worktree holds them.
for s in "$targets"/*; do
	[ -d "$s" ] || continue
	case "${s##*/}" in pool.[0-9]*) continue ;; esac
	held "$s" || rm -rf "$s"
done

# The free slot used last (its folder is touched when taken), else a new one with the lowest free number.
tgt=""
for s in $(ls -dt "$targets"/pool.[0-9]* 2>/dev/null); do
	if [ -d "$s" ] && ! held "$s"; then tgt="$s"; break; fi
done
if [ -z "$tgt" ]; then
	n=1; while [ -e "$targets/pool.$n" ]; do n=$((n + 1)); done
	tgt="$targets/pool.$n"
fi
mkdir -p "$tgt"

# Over the cap, wipe the slot before use; it is free, so no run is building or running in it.
max_kb=$(( ${FACTORY_TARGET_MAX_GB:-8} * 1024 * 1024 ))
if [ "$(du -sk "$tgt" 2>/dev/null | cut -f1)" -gt "$max_kb" ]; then
	find "$tgt" -mindepth 1 -maxdepth 1 -exec rm -rf {} + && echo "factory: build slot $tgt was over ${FACTORY_TARGET_MAX_GB:-8}G, wiped" >&2
fi
touch "$tgt"
ln -s "$tgt" "$wt/$name"

# At most FACTORY_BUILD_SLOTS folders: past that, the free slots used longest ago are removed (a held slot never is,
# so a crowd of live runs may go over for a while).
max="${FACTORY_BUILD_SLOTS:-6}"
all="$(ls -dt "$targets"/pool.[0-9]* 2>/dev/null)"
count="$(grep -c . <<<"$all")"
for s in $(tail -r <<<"$all"); do
	[ "$count" -gt "$max" ] || break
	[ "$s" = "$tgt" ] && continue
	held "$s" && continue
	rm -rf "$s" && count=$((count - 1))
done

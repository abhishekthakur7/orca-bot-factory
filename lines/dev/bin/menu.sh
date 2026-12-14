#!/usr/bin/env bash
# Presses a status-menu item of one Puff host, found by its pid (#208/#216). System Events finds a process by name and every
# unbundled tobi-host has the same name, so its presses land on whichever run's app it finds first. Real use presses menus here only.
#   menu.sh <pid> list                       the status menu with its submenus (* marks the checked item)
#   menu.sh <pid> press <item> [<subitem>]   press an item by its exact title (the status line and "Chat with Puff…" use a real ellipsis)
# The host's pid: pgrep -f "$(git rev-parse --show-toplevel)/target/debug/tobi-host" (this worktree's app only).
# exit 0 done · 2 no menu (the app is gone, or no Accessibility permission) · 3 belongs to another pid, nothing pressed · 4 no such item
. "$(dirname "$0")/lib.sh"
[ $# -ge 2 ] || die "usage: menu.sh <pid> list | press <item> [<subitem>]"
tool="$(swift_tool axpid)" || die "could not build factory/bin/axpid.swift"
exec "$tool" "$@"

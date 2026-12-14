#!/usr/bin/env bash
# exit 0 when Claude Fable is out of limit (its own limit or the account's 5-hour/weekly limit), exit 1 when usable.
# The reading is claude-limited.sh's (see there).
exec "$(dirname "$0")/claude-limited.sh" fable

#!/usr/bin/env bash
# Stuck work report (see board.py): stuck.sh [--precheck|--mark-reported]
exec python3 "$(dirname "$0")/board.py" stuck "$@"

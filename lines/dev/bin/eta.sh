#!/usr/bin/env bash
# ETAs for factory issues (see board.py): eta.sh <n>|--all [--dry-run] [--repromise]
exec python3 "$(dirname "$0")/board.py" eta "$@"

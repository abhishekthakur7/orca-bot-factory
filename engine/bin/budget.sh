#!/usr/bin/env bash
# Weekly token budget (#3): is this station over its budget for the last 7 days? tick.sh asks before it dispatches a model run.
#   budget.sh <section>   exit 0: over budget (prints "<rule> <spent>/<limit> tokens"); 1: within budget or no budget set;
#                         2: the spend cannot be read (prints why); tick.sh then dispatches as before, the factory never stops on it.
# The spend is not counted a second way: it is read from Bot Metrics' summary.json (FACTORY_BUDGET_FILE, written by the Bot Metrics
# plugin after each scan, spec/bot-metrics-summary in ngoclinh93qt/orca-bot-metrics), which covers the last `days` (7) days.
# FACTORY_BUDGET (config.sh): space-separated rules, "<name>=<tokens>", tokens as a number or with k, M or B (1.5B = 1500000000):
#   all=<tokens>           every bot run counted in the file (.totals.tokens): one budget for the whole machine
#   <section glob>=<tokens> this station's own spend (.byStation["<section>"]): the first glob that matches the section counts,
#                          as in FACTORY_LEASE_TTL. Bot Metrics writes byStation from 0.8.0 (its #26), keyed as the run's prompt
#                          names the station; with an older plugin a station rule reads as "cannot be read" (exit 2) and only all= works.
# FACTORY_BUDGET_MAX_AGE_H (default 24): an older file is not trusted (the plugin writes it only while its panel is open).
# Tests: BUDGET_NOW=<epoch>; test: factory/tests/budget-test.sh
set -uo pipefail
sec="${1:?usage: budget.sh <section>}"
cfg="$(dirname "$0")/../config.sh"
# shellcheck source=/dev/null
[ ! -f "$cfg" ] || . "$cfg" # FACTORY_BUDGET and FACTORY_BUDGET_MAX_AGE_H; the environment wins, as config.sh reads ${X:-default}
rules="${FACTORY_BUDGET:-}"
[ -n "$rules" ] || { echo off; exit 1; }
file="${FACTORY_BUDGET_FILE:-$HOME/.orca/state/bot-metrics/summary.json}"
now="${BUDGET_NOW:-$(date +%s)}"
maxh="${FACTORY_BUDGET_MAX_AGE_H:-24}"

tokens() { # 12, 40k, 1.5M, 2B → an integer; empty if not a number
	python3 -I -c 'import sys,re
m=re.fullmatch(r"([0-9]+(?:\.[0-9]+)?)([kKmMbBgG]?)", sys.argv[1])
print(int(float(m.group(1))*{"":1,"k":10**3,"m":10**6,"b":10**9,"g":10**9}[m.group(2).lower()]) if m else "")' "$1"
}

all="" mine="" rule=""
for p in $rules; do
	name="${p%%=*}"; lim="$(tokens "${p#*=}")"
	[ "$p" != "$name" ] && [ -n "$lim" ] || { echo "unreadable: FACTORY_BUDGET rule '$p'"; exit 2; }
	if [ "$name" = all ]; then [ -n "$all" ] || all="$lim"; continue; fi
	# shellcheck disable=SC2254
	[ -n "$rule" ] || case "$sec" in $name) rule="$name" mine="$lim" ;; esac
done
[ -n "$all$mine" ] || { echo "no rule for $sec"; exit 1; }

[ -f "$file" ] || { echo "unreadable: no $file (open the Bot Metrics panel once)"; exit 2; }
read -r v gen tot by < <(jq -r '[(.v // "" | tostring), (.generatedAt // "" | tostring), (.totals.tokens // "" | tostring),
	(if (.byStation | type) == "object" then "yes" else "no" end)] | @tsv' "$file" 2>/dev/null) || { echo "unreadable: $file is not JSON"; exit 2; }
[ "$v" = 1 ] || { echo "unreadable: $file has version '$v', not 1"; exit 2; }
case "$gen" in '' | *[!0-9]*) echo "unreadable: $file has no generatedAt"; exit 2 ;; esac
age=$((now - gen / 1000))
[ "$age" -le $((maxh * 3600)) ] || { echo "unreadable: $file is $((age / 3600)) hours old (over $maxh; open the Bot Metrics panel)"; exit 2; }

if [ -n "$all" ]; then
	case "$tot" in '' | *[!0-9]*) echo "unreadable: $file has no totals.tokens"; exit 2 ;; esac
	[ "$tot" -lt "$all" ] || { echo "all $tot/$all tokens"; exit 0; }
fi
if [ -n "$mine" ]; then
	[ "$by" = yes ] || { echo "unreadable: $file has no byStation (update Bot Metrics to 0.8.0 or newer)"; exit 2; }
	spent="$(jq -r --arg s "$sec" '.byStation[$s] // 0 | floor' "$file" 2>/dev/null)"
	case "$spent" in '' | *[!0-9]*) echo "unreadable: byStation.$sec is not a number"; exit 2 ;; esac
	[ "$spent" -lt "$mine" ] || { echo "$rule $spent/$mine tokens"; exit 0; }
fi
echo "within budget"; exit 1

#!/usr/bin/env bash
# Flags project-specific lines in the bots' shared memory (#7). One bot team serves every project, and each bot's
# ~/.orca/bots/<name>/MEMORY.md and memory/*.md are loaded or read in every run, whatever the project. The souls keep a lesson
# about one project in memory/<project>/ instead; this script checks that rule instead of trusting it. It only reports: it
# moves and deletes nothing, because only the bot (or the owner) can tell what a line means.
#   memory-check.sh            exit 0: nothing flagged; 1: flagged lines printed as <bot>/<file>:<line>: <text> (<why>); 2: no bots folder
# Flags, for this project (config.sh): its name (the main checkout's folder name, as the run prompts say "Project: <name>"),
# its GitHub repo, its checkout path, and issue or PR numbers (pr#12, issue #12, #123: numbers belong to one repo).
# memory/<any folder>/ is not read: that is where project lessons go.
# Tests: FACTORY_BOTS_DIR=<dir> stands in for ~/.orca/bots; test: factory/tests/memory-check-test.sh
set -uo pipefail
cfg="$(dirname "$0")/../config.sh"
# shellcheck source=/dev/null
[ ! -f "$cfg" ] || . "$cfg"
bots="${FACTORY_BOTS_DIR:-$HOME/.orca/bots}"
[ -d "$bots" ] || { echo "memory-check: no bots folder $bots" >&2; exit 2; }
exec python3 -I - "$bots" "${FACTORY_MAIN_CHECKOUT:-}" "${FACTORY_REPO:-}" <<'PY'
import sys, os, re, glob
bots, checkout, repo = sys.argv[1], sys.argv[2].rstrip("/"), sys.argv[3]
project = os.path.basename(checkout) if checkout else ""
rules = []
def word(w, why):
    if len(w) >= 3: rules.append((re.compile(r"(?<![\w-])" + re.escape(w) + r"(?![\w-])", re.I), why))
if checkout and checkout != "/path/to/app": rules.append((re.compile(re.escape(checkout)), "this project's checkout path"))
if "/" in repo and repo != "acme/app":
    rules.append((re.compile(re.escape(repo), re.I), "this project's GitHub repo"))
    if repo.split("/", 1)[1].lower() != project.lower(): word(repo.split("/", 1)[1], "this project's repo name")
if project and project != "app": word(project, "this project's name")
rules.append((re.compile(r"\b(?:pr|issue)\s?#\d+|(?:^|[\s(\[])#\d{2,}\b", re.I), "an issue or PR number"))
found = 0
for home in sorted(glob.glob(os.path.join(bots, "*", ""))):
    files = [os.path.join(home, "MEMORY.md")] + sorted(glob.glob(os.path.join(home, "memory", "*.md")))
    for f in files:
        if not os.path.isfile(f): continue
        for n, line in enumerate(open(f, errors="replace"), 1):
            why = [w for r, w in rules if r.search(line)]
            if why:
                found += 1
                print(f"{os.path.relpath(f, bots)}:{n}: {line.strip()[:160]} ({', '.join(dict.fromkeys(why))})")
if found:
    print(f"memory-check: {found} line(s) in shared memory look specific to {project or 'this project'}: "
          f"move each to memory/{project or '<project>'}/ in that bot's home, or reword it as a lesson for any project.")
sys.exit(1 if found else 0)
PY

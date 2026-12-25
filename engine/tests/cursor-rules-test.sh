#!/usr/bin/env bash
# Checks the form of bots/cursor-cli.json, the deny rules for bots on Cursor: Cursor ignores a rule in a form it does not know, without
# saying so. The template is not installed with the factory, so ./test.sh names its repository in FACTORY_SRC; an installed copy
# of this test has nothing to check. Run: ./test.sh, or bash engine/tests/cursor-rules-test.sh in the repository.
set -u
here="$(cd "$(dirname "$0")" && pwd -P)"
f="${FACTORY_SRC:-$here/../..}/bots/cursor-cli.json"
if [ ! -f "$f" ]; then
	[ -z "${FACTORY_SRC:-}" ] || { echo "FAIL no $f"; exit 1; }
	echo "skip: bots/cursor-cli.json is not here"; echo PASS; exit 0
fi
python3 -I - "$f" <<'PY'
import json, re, sys
fails = 0
def check(name, bad):
    global fails
    print(f"FAIL {name}: {bad}" if bad else f"ok   {name}")
    fails += bool(bad)
def problems(perm):  # → {check: the rules that break it}
    deny = perm.get("deny") or []
    shell = [r[6:-1] for r in deny if r.startswith("Shell(")]
    files = [re.sub(r"^(Read|Write)\(|\)$", "", r) for r in deny if re.match(r"(Read|Write)\(", r)]
    twin = lambda r: r.replace(":", " ", 1) if ":" in r else r + "*"
    return {
        "allow is empty": [] if perm.get("allow") == [] else [perm.get("allow")],
        "there are shell and file rules": [] if shell and files else ["none"],
        "only known rule kinds": [r for r in deny if not re.fullmatch(r"(Shell|Read|Write|Mcp)\([^()]+\)", r)],
        "no rule twice": sorted({r for r in deny if deny.count(r) > 1}),
        "shell rules: a bare command, or command:arguments": [r for r in shell if not re.fullmatch(r"[^\s:*]+(:\S.*)?", r)],
        "each shell rule has its rtk: and rtk:proxy twin": [r for r in shell if not r.startswith("rtk:")
            and not {"rtk:" + twin(r), "rtk:proxy " + twin(r)} <= set(shell)],
        "file rules: a full path or **/": [r for r in files if not r.startswith(("/", "**/"))],
        "home folders only as /Users/<you>": [r for r in deny if re.search(r"/(Users|home)/(?!<you>/)", r) or "~" in r],
    }
perm = json.load(open(sys.argv[1], encoding="utf-8"))["permissions"]
for name, bad in problems(perm).items(): check(name, bad)
# git takes a force flag or +branch anywhere after push, and options such as -C <dir> before it. Broader patterns (git:*push*)
# would also block a commit whose message mentions push.
must = ["git:" + a for a in ("push -uf*", "push * -uf*", "-* push* -uf*", "push *--mirror*", "-* push*--mirror*", "push *--delete*", "-* push*--delete*",
    "push -d*", "push * -d*", "-* push* -d*", "push * :*", "-* push* :*")]
must += ["gh:" + a for a in ("pr -R * merge", "pr -R * merge *", "pr --repo * merge", "pr --repo * merge *", "pr -* merge", "pr -* merge *", "api *PUT*/merge*", "api */merge*PUT*",
    "api *mergePullRequest*", "auth status *--show-token*", "auth status * -t*")]
check("deleting a branch, and merging by another way, are denied, with the twins", [f"Shell({r})" for a in must
    for r in (a, "rtk:" + a.replace(":", " ", 1), "rtk:proxy " + a.replace(":", " ", 1)) if f"Shell({r})" not in perm["deny"]])
force = ["push --force*", "push -f*", "push *--force*", "push * -f*", "push * +*", "-* push*--force*", "-* push* -f*", "-* push* +*"]
check("every form of a forced push is denied", [a for a in force if f"Shell(git:{a})" not in perm["deny"]])
check("no rule that starts with a star after git", [r for r in perm["deny"] if r.startswith("Shell(git:*")])
# The checks themselves: each of these rules must be refused.
for rule in ("Shell(ls -la*)", "Shell(gh:pr merge*)", "Shell(git:push -f*)", "Write(.cursor/**)", "Read(notes.txt)", "Read(/Users/ann/.ssh/**)", "Read(~/.ssh/**)", "Bash(ls)"):
    check(f"refused: {rule}", [] if any(rule[rule.index("(") + 1:-1] in str(b) for b in problems({"allow": [], "deny": [rule]}).values()) else ["accepted"])
print("PASS" if not fails else f"FAILED: {fails}")
sys.exit(1 if fails else 0)
PY

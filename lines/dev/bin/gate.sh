#!/usr/bin/env bash
# Machine gate (instead of CI, GitHub Actions is out of quota): scan for secrets, push the branch, run tools/dev/verify.sh,
# writes the commit status "factory/checks" to GitHub. Only this script may write the status.
# The gate judges the PR's tree with origin/main's rules: lib.sh hands a copy started from a worktree to $STATE/bin/gate.sh
# (ledger.sh), which runs origin/main's gate.sh, and verify.sh is read from that same main commit, never from the PR branch.
# gate.sh --checkpoint (#4): a builder's work in progress, before its PR exists. The same secret scan, then the push; no
# verify.sh and no status, so a lost run or machine loses at most one step. Refused once the branch has an open PR: a new
# commit there needs the whole gate.
. "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"
checkpoint=""; [ "${1:-}" != --checkpoint ] || checkpoint=1
branch="$(git rev-parse --abbrev-ref HEAD)"
[ "$branch" != "$FACTORY_BASE" ] || die "do not run the gate on $FACTORY_BASE; use gate-main.sh"
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "uncommitted changes"
if [ -n "$checkpoint" ]; then
	open="$(gh pr list -R "$FACTORY_REPO" --head "$branch" --state open --json number --jq '.[0].number // empty')" \
		|| die "could not read whether $branch has an open PR; checkpoint not pushed"
	[ -z "$open" ] || die "PR #$open is open on $branch: a checkpoint would move its head without a gate status. Run factory/bin/gate.sh instead."
fi
sha="$(git rev-parse HEAD)"
log="$STATE_DIR/logs/gate-${sha:0:12}.log"
# Gate failed: copy the (masked) log to its own file named by SHA and failure time so a rerun does not overwrite it. Keeps the newest 20.
keep_fail_log() {
	local keep="${log%.log}-fail-$(date -u +%Y%m%dT%H%M%SZ).log"
	cp "$log" "$keep"
	ls -t "$STATE_DIR"/logs/gate-*-fail-*.log | tail -n +21 | xargs rm -f
	echo "$keep"
}
# Scan for secrets BEFORE the first push: no Git object leaves the machine while in doubt. A scanner error also stops.
# Only masked facts are written (rule name, file, commit); never the matching line itself.
# The built-in patterns below always run; gitleaks runs first when installed (its default rules miss the project's key file, #272).
# Without gitleaks every run says so (in its output and the run log's note).
scanner=builtin; command -v gitleaks >/dev/null && scanner=gitleaks+builtin
# Built-in rules as name/pattern pairs: a line of the project's key file (tools/dev/export-keychain-to-env.sh) with a value,
# a quoted key assignment, and the current OpenAI, Anthropic, AWS, GitHub, Google and Linear key shapes.
builtin_rules=(
	key-assignment '(api[_-]?key|secret|token|password)["'"'"' ]*[:=] *["'"'"'][A-Za-z0-9_\-]{16,}'
	puff-key-file 'PUFF_SECRET__[A-Za-z0-9_]+=["'"'"']?[^"'"'"' \$]{16,}'
	openai-key 'sk-[A-Za-z0-9]{20,}|sk-proj-[A-Za-z0-9_\-]{20,}'
	anthropic-key 'sk-ant-[A-Za-z0-9_\-]{20,}'
	aws-access-key 'AKIA[0-9A-Z]{16}'
	private-key '-----BEGIN [A-Z ]*PRIVATE KEY'
	github-token 'gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{50,}'
	google-api-key 'AIza[0-9A-Za-z_\-]{30,}'
	linear-api-key 'lin_api_[A-Za-z0-9]{30,}'
)
# Prints RuleID/File/Commit once per rule and file (the newest commit that added it, in git log order) that a built-in rule matches in the scan file;
# returns 1 if any did. Runs in a subshell: LC_ALL=C for every tool, so non-UTF-8 bytes do not make grep, cut or sed drop lines.
builtin_findings() {
	export LC_ALL=C
	local i hits=""
	for ((i = 0; i < ${#builtin_rules[@]}; i += 2)); do
		# grep -n reads the file directly (grep -q in a pipe sends SIGPIPE upstream); cut keeps only the line number.
		# || true: a rule with no match must not fail the pipeline (pipefail + the ERR trap in lib.sh would log a false error).
		hits="$hits$({ grep -n -a -E -i "^\+.*(${builtin_rules[i+1]})" "$1" || true; } | cut -d: -f1 | sed "s/\$/:${builtin_rules[i]};/" | tr -d '\n')"
	done
	[ -n "$hits" ] || return 0
	awk -v hits="$hits" '
		BEGIN { n = split(hits, h, ";"); for (i = 1; i <= n; i++) if (split(h[i], p, ":") == 2) rule[p[1]] = rule[p[1]] " " p[2] }
		/^commit / { commit = $2 }
		# The file comes from the "+++ b/<path>" header (Git adds a tab after a path with a space), not "diff --git a/<path> b/<path>",
		# which cannot be split when the path itself contains " b/" (#272 K3). Only header lines count, never a hunk line.
		/^diff --git / { file = ""; header = 1 }
		/^@@ / { header = 0 }
		header && /^\+\+\+ b\// { file = substr($0, 7); sub(/\t$/, "", file) }
		(NR in rule) { m = split(rule[NR], r, " "); for (k = 1; k <= m; k++) { key = r[k] SUBSEP file
			if (!(key in seen)) { seen[key] = 1; print "RuleID: " r[k]; print "File:   " file; print "Commit: " commit } } }' "$1"
	return 1
}
scan_secrets() {
	echo "== secret scan (before push), scanners: $scanner"
	git fetch -q origin "$FACTORY_BASE" || { scanner=none; echo "scanner error: could not fetch origin/$FACTORY_BASE"; return 2; }   # no scanner ran (#272 K5)
	local range="origin/$FACTORY_BASE..HEAD" out rc
	if [ "$scanner" != builtin ]; then
		# -v prints each finding (with --redact the value is masked); only its RuleID, File and Commit lines are kept.
		out="$(gitleaks git -v --no-color --log-opts="$range" --redact --no-banner . 2>&1)"; rc=$?
		[ "$rc" -eq 0 ] || scanner=gitleaks   # the built-in patterns do not run after a gitleaks finding or error; the run log says so
		case $rc in
		0) ;;   # clean: the built-in patterns still run
		1) echo "secret found by gitleaks (value masked):"; printf '%s\n' "$out" | grep -E '^[[:space:]]*(RuleID|File|Commit):' || true; return 1 ;;
		*) echo "scanner error: gitleaks exited $rc"; return 2 ;;
		esac
	fi
	# Every commit (including secrets removed in a later commit) plus the combined diff with base. A merge commit is shown as
	# --remerge-diff: only what the merge itself adds over git's own merge of its parents (a hand edit, a conflict fix), so
	# history merged in from main or upstream, already scanned or already on main, is not reported again (#1). Without
	# --remerge-diff (git before 2.36), -m diffs a merge against each parent: nothing is missed, but merged-in lines are scanned too.
	trap 'rm -f "$log.scan"' EXIT
	local merges=--remerge-diff
	git log -1 --format= --remerge-diff HEAD >/dev/null 2>&1 || { merges=-m; echo "warning: git $(git --version | cut -d' ' -f3) has no --remerge-diff; merge commits are diffed against each parent (-m)"; }
	# core.quotePath=false: a non-ASCII path stays as written in the diff header, so the finding names the repository path.
	{ git -c core.quotePath=false log -p "$merges" --format='commit %h' "$range" && echo "commit combined-diff-with-$FACTORY_BASE" && git -c core.quotePath=false diff "origin/$FACTORY_BASE...HEAD"; } >"$log.scan" 2>/dev/null || { rm -f "$log.scan"; case $scanner in gitleaks+builtin) scanner=gitleaks ;; *) scanner=none ;; esac; echo "scanner error: git log/diff failed"; return 2; }
	local found
	found="$(builtin_findings "$log.scan")" || { rm -f "$log.scan"; echo "secret found by the built-in patterns (value not recorded):"; printf '%s\n' "$found"; return 1; }
	rm -f "$log.scan"
}
[ "$scanner" != builtin ] || echo "warning: gitleaks is not installed; the secret scan uses only the built-in patterns"
scan_rc=0; scan_secrets >"$log" 2>&1 || scan_rc=$?
if [ "$scan_rc" -ne 0 ]; then
	reason=secret; [ "$scan_rc" -ne 1 ] && reason=scanner
	kept="$(keep_fail_log)"; log_run gate "$sha" "fail:$reason" 0 "scanner=$scanner $kept"; echo "GATE=fail:$reason (not pushed${checkpoint:+, checkpoint}) LOG=$kept"; tail -40 "$log"; exit 1
fi
push_branch "$branch"
if [ -n "$checkpoint" ]; then log_run gate "$sha" checkpoint 0 "scanner=$scanner $branch"; echo "CHECKPOINT=pushed $branch ${sha:0:12}"; exit 0; fi
post() { gh api -X POST "repos/$FACTORY_REPO/statuses/$sha" -f state="$1" -f context="$FACTORY_STATUS_CONTEXT" -f description="$2" >/dev/null; }
post pending "verify.sh running on the machine"
fail=""
# origin/main's verify.sh (the commit ledger.sh runs, else origin/main as just fetched), run on this tree: bash -c sets $0 to
# the tree's own verify.sh path, so its repo_root is this worktree. A PR that edits verify.sh does not change how it is judged.
verify_ref="${FACTORY_LEDGER_SHA:-origin/$FACTORY_BASE}"
{
	echo "== tools/dev/verify.sh (as on ${verify_ref:0:12})"
	if verify_src="$(git show "$verify_ref:tools/dev/verify.sh")"; then
		bash -c "$verify_src" "$REPO_ROOT/tools/dev/verify.sh" || fail="verify"
	else echo "could not read tools/dev/verify.sh on $verify_ref"; fail="verify-source"; fi
} >>"$log" 2>&1
if [ -z "$fail" ]; then
	post success "verify.sh green (3 E2E) · log $(basename "$log")"; log_run gate "$sha" pass 0 "scanner=$scanner"; echo "GATE=pass LOG=$log"
else
	kept="$(keep_fail_log)"; post failure "failed: $fail · log $(basename "$kept")"; log_run gate "$sha" "fail:$fail" 0 "scanner=$scanner $kept"; echo "GATE=fail:$fail LOG=$kept"; tail -40 "$log"; exit 1
fi

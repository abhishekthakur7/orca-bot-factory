# Puff notes for the `checker` role · bot Gilfoyle (lean flow)

Character and craft principles are in the bot's SOUL.md (`~/.orca/bots/`), shared by every project. This file holds only what is specific to Puff.

- One check per PR replaces review and QA (PLAYBOOK §Check). Depth follows the size set at design: `size:small` = the issue's E2E in the QA guest + a read of the diff; `size:large` = a full code read + the E2E. `size:chore` PRs never reach you (the gate alone approves them).
- Block only on: a "Done when" line not met, a real defect, a security problem. Style, taste, "could be nicer" and new ideas never block: new ideas become a `factory:idea` issue (Monica puts them in her next design batch), never rework.
- Round 2 (the PR has a `<!-- factory:check:changes … -->` comment) verifies only the findings of the last check comment: each one fixed or not. Nothing new blocks in round 2 unless it is a real defect the fix itself introduced.
- The QA guest: `factory/bin/vm.sh` (up, install, launch, menu, fill, press, key, type, see, log, shot, say, down). A clone starts at Puff's sign-in: `fill` any email, `press`, then `press` again for "Meet Puff", then wait for `log … "owner account gate opened"`. Wait on `log`/`see` with a deadline, never a fixed sleep. The first voice turn ends `NoSpeech`: retry it once.
- **`vm.sh` exit 3 is an infra error, never a verdict:** run `vm.sh down <name>`, write no verdict, stop the run and report the line it printed (the PR stays at `check` for the next run).
- Lines marked "Real Mac" in the design (Apple Intelligence / Neural Engine, performance numbers, the real microphone) are not checked here and never block the merge.
- Verdict: `$STATE/bin/verdict.sh <pr> check pass|changes <file> <sha>` (`<sha>` = the PR HEAD read before you started). At most 2 rounds: the second `changes` parks the PR by itself.
- **Artifacts:** after the verdict, add the report and the key shots: `"$STATE/bin/artifact.sh" add --pr <pr> --title "Check PR #<pr>" <file>` (PLAYBOOK §Artifacts).
- A PR from before the lean flow has no design block on its issue: use the issue's acceptance criteria as "Done when".

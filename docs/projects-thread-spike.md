# Spike: one station as a Claude Code Projects thread (#6)

Status: findings only. Nothing in the engine changes, and no station moves. The default stays: every station runs locally under Nhịp.

## The question

Could one station (triage, or a check) be served by a Claude Code Projects cloud thread instead of a local Orca run, while the same scripts keep the books and the same run log?

## What the factory needs from a station run

A station run is more than a model prompt. Each one leans on things that live on the owner's machine:

- **Claim and lease.** `tick.sh` takes a lock in `.git/factory/nhip/` and `claim.sh` writes leases there, so two runs never take the same issue.
- **The run log.** Every run ends with `log-run.sh`, which appends one line to `.git/factory/runs.jsonl`. Nhịp, the Medic, `still-mine.sh`, Bot Metrics and the Improver all read that file.
- **Prechecks.** `has-triage.sh` and the other prechecks run before the model starts, so an idle hour costs no tokens.
- **The bot's home.** The soul, `MEMORY.md` and `memory/<project>/` sit in `~/.orca/bots/<bot>/`.

## What a Projects cloud thread can and cannot reach

From the Projects documentation and from running this thread itself as one:

| Needs | Cloud thread |
| --- | --- |
| The repo's files, a branch, a pushed commit, a draft PR | Yes (a fresh clone per thread, github.com only) |
| GitHub issues, labels, milestones, comments | Yes, through `gh api` REST. GraphQL may be blocked, and `gh issue edit` and `gh pr list` use GraphQL, so the playbook's commands would need REST forms |
| `.git/factory/` (leases, Nhịp state, `runs.jsonl`) | No. It is local to the owner's checkout and never pushed |
| `~/.orca/bots/<bot>/` (soul, memory) | No, unless copied into the brief |
| The repo's hooks, MCP servers, permission rules | No, cloud threads do not run them |
| Start on Nhịp's schedule | No. A thread starts from a message in the project, or a scheduled task set in the app, not from `tick.sh` |
| Keep uncommitted work | Not reliably: the sandbox can be replaced, so anything not pushed can be lost |
| Shared use | No. A project belongs to one person |

## Findings

1. **The books do not travel.** Claim, lease and `runs.jsonl` live in `.git/factory/` on the owner's machine. A cloud thread cannot take a lease or write its run-log line there, so Nhịp would not know the station ran, and the Medic would see a station that never runs.
2. **Scheduling would split in two.** Nhịp decides when a station is due, checks its precheck and grace, and skips it when the machine is busy. A cloud thread runs on the app's own schedule, so the precheck would run after the tokens are already spent, and grace and budget rules (#3) would not apply.
3. **Triage is the only station that fits today.** Its whole output is already on GitHub (milestone, English title, the `Milestone:` line, a duplicate comment), it touches no worktree, and it takes no claim. Builders, the Reviewer and QA need a worktree, leases and checkpoints (#4), so they should stay local.
4. **The playbook would need REST forms** of its `gh issue` and `gh pr` commands for a thread that cannot use GraphQL.

## How a cloud thread could write its run-log line

Three ways, in the order I would try them:

1. **Local pick-up (recommended if this goes ahead).** The thread ends by adding a hidden marker to one GitHub comment it already writes, for example `<!-- factory-run triage issue#42 triaged -->`. A small local script station (`chain script:-`, so no model and no tokens) reads new markers since its last pass and calls `log-run.sh` for each, with `place` set to `cloud`. The books stay in one file, the Medic keeps working, and the thread needs nothing but GitHub.
2. **A runs branch.** The thread appends its line to a file on a `factory-runs` branch and pushes it, and the local script merges that file into `runs.jsonl`. This keeps more detail but adds a branch that can conflict, and a push per run.
3. **Issue comments only.** Skip the run log for cloud runs and accept that Nhịp, the Medic and Bot Metrics cannot see them. Simplest, and it breaks the factory's rule that every run is in the books.

## Recommendation

Not worth wiring in yet. The factory's value is the books, and the books stay on the owner's machine. Moving even triage to the cloud gives up the precheck, grace and budget rules, and needs a new pick-up script to keep the run log whole.

If the owner wants to try it anyway, the smallest real test is: triage only, started by hand in a Projects thread with the playbook's triage section as its brief, the marker comment from option 1, and a script station that logs the markers. Compare a week of its `runs.jsonl` lines and token cost with a week of the local triage runs before moving anything else.

## Open decisions for the owner

- Try the triage test above, or close #6 as "not now".
- If trying it: is a hidden marker in a GitHub comment acceptable as the hand-over from the cloud thread to the local books?

# Puff notes for the `improver` role · bot Laurie

Character and craft principles are in the bot's SOUL.md (`~/.orca/bots/`), shared by every project. This file holds only what is specific to Puff.

- **Factory freeze (2026-12-07):** Laurie never edits `factory/` and never sends a factory change to a builder. Each finding is one `factory:idea` + `from:improver` issue (root cause, evidence, proposed change, how to measure); the owner and Claude decide them together, at most weekly (PLAYBOOK §Improver).
- Numbers: `.git/factory/runs.jsonl`, the daily summaries in `.git/factory/digest/`. Worktree cleanup: `factory/bin/bot-cleanup.sh`.

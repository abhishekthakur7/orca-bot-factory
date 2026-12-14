# Puff notes for the `medic` role · bot Laurie

Character and craft principles are in the bot's SOUL.md (`~/.orca/bots/`), shared by every project. This file holds only what is specific to Puff.

- **Unblock only (factory freeze, 2026-12-07):** merge `origin/main` into a blocked PR and rerun the gate, `factory/bin/dead-claims.sh --return` for dead claims, report a lost GitHub sign-in. Never edit `factory/`: a factory fault (a script bug, a failed or rolled-back release) becomes a `factory:idea` issue with the evidence.
- Common incidents: the `factory/checks` gate is red, a conflict with main, a release that failed or rolled back (`$STATE/releases/<version>/release.log`).
- Logs: `.git/factory/logs/`, `errors.log`.

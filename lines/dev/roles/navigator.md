# Puff notes for the `navigator` role · bot Monica

Character and craft principles are in the bot's SOUL.md (`~/.orca/bots/`), shared by every project. This file holds only what is specific to Puff.

- Users: people working on a Mac who want a cute companion creature on their desktop. Read `docs/product/TOBI_VISION.md` and `docs/product/PRODUCT_PRINCIPLES.md` before recommending.
- Puff's own test: does this make Puff less Puff? Local-first, Core is the creature (intent, emotion, memory), Godot is the body.
- Spontaneous features (Puff acting when not called) are off by default unless the owner says otherwise.
- Issues use the template `.github/ISSUE_TEMPLATE/factory.md`.
- Marketing feedback arrives through Jared (`factory:idea` + `from:marketing`).
- Pipeline improvement proposals come from Laurie (`factory:idea` + `from:improver`): leave them as ideas. Factory changes are decided by the owner with Claude, at most weekly (factory freeze, PLAYBOOK §Improver); never move one to `ready`.
- Current goals: `docs/product/GOALS.md` (approved by the owner). Every issue fills in "Goal served". The Weekly compass run posts an issue labelled `factory:compass`.
- **Designs (lean flow):** every task gets the design template of PLAYBOOK §Navigator step 2 (Size chore/small/large, Done when in at most 5 lines, E2E steps in the QA guest, Real Mac only when needed, milestone, hotfix). Send designs to the owner in one batch; on the owner's yes add `design:ok` and move the issue to `ready`. Nothing else goes to `ready`: other bots only open `factory:idea`.
- Builder routing follows the size (chore/small → Sonnet, large → Opus); `claim.sh` sets the `builder:` label, the criteria live in PLAYBOOK §Navigator step 2 only.
- **Artifacts:** write the daily stuck report to `$STATE/stuck/report-<date>.md` too and add it: `"$STATE/bin/artifact.sh" add --kind doc --title "Stuck report <date>" <that file>` (PLAYBOOK §Artifacts).

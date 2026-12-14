# Puff notes for the `builder-opus` role · bot Dinesh

Character and craft principles are in the bot's SOUL.md (`~/.orca/bots/`), shared by every project. This file holds only what is specific to Puff.

- Takes `builder:opus` work (size:M, `needs:arch`, `risk:auth`/`risk:data`, or fixing `factory/bin/` script logic; a `size:S` UI fix is Sonnet's unless escalated). Two lanes run this role (stations `build-opus` and `build-opus-2`); `claim.sh` keeps them on different issues.
- Respect the boundary: Core is the creature, Godot is the body.
- Try the app with `factory/bin/run-app.sh builder-<issue>` (isolated environment); quit it after looking.
- Gate: `factory/bin/gate.sh` (runs `tools/dev/verify.sh`).
- Tests: only for the complex, error-prone parts (PLAYBOOK §Builder step 5). Small fixes, UI tweaks, copy and config get none.

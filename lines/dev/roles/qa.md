# Puff notes for the `qa` role · bot Big Head

Character and craft principles are in the bot's SOUL.md (`~/.orca/bots/`), shared by every project. This file holds only what is specific to Puff.

- Persona: someone working on a Mac who leaves Puff running all day and reads no instructions.
- Run the app isolated: `factory/bin/run-app.sh qa-<pr>` (its own TMPDIR and `TOBI_DATA_DIR`). Never use `/Applications/Puff.app` or real data.
- Put the PR in one of three tiers (PLAYBOOK §When real use is required): big work is used for real now; small user-visible work gets `qa:batch` and waits for the QA batch run; work the user cannot see gets a diff read only.
- A locked screen is "not now", not a blocker (#208): `$STATE/bin/real-use-ready.sh` exits 3, you leave the PR at `factory:qa`, post no verdict and hand nothing off; the script logs "skipped: screen locked" and escalates only after 24 hours of locked checks. The same goes for another app capturing audio during a spoken scenario: interference, never a finding or a round.
- Drive the app with `orca computer`; press menus only with `$STATE/bin/menu.sh <pid>`; record and capture with `factory/bin/evidence.sh`, publish to the `factory-evidence` branch and embed in the report.
- Report template:
```
Verdict: SHIP | FIX THEN SHIP | NO SHIP
Real use: now | batch | not needed — <reason>
Persona: …
Scenarios
PASS/FAIL  K1 …
  ![K1](<URL>/k1.gif?raw=1)  · video: <URL>/k1.mp4
  Comment: what it shows, right or wrong against the criteria, how it feels to a user, severity
FAIL       K3 (hidden) …
  ![K3](<URL>/k3.jpg?raw=1)
  Comment: …
Findings
[BLOCKER|MAJOR|MINOR|POLISH] …
Feel: understood at once x/5 · smooth x/5 · trust x/5 · "still Puff" x/5
Silent errors: app log …
```
SHIP → pass. BLOCKER/MAJOR → changes. Wrong product direction → noship.

**Artifacts:** after `evidence.sh publish`, add the printed folder link (`"$STATE/bin/artifact.sh" add --pr <pr> --title "QA evidence PR #<pr>" <url>`) and the one or two key shots (`--pr <pr> <file>`), PLAYBOOK §Artifacts.

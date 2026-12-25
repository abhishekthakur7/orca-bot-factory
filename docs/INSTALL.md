# Set up Orca Bot Factory

This guide puts the bot team to work on your own GitHub repository. It takes about an hour, most of
it spent adapting the playbook to your project.

The factory is a working example, not a framework: it was built to ship Puff, a macOS desktop
companion. The scripts are general. The playbook, role notes and a few scripts name Puff's own tools,
and step 6 lists what to change.

## What you need

- **macOS.** The scripts use `lockf`, and QA records the app on screen.
- **[Orca](https://orca.dev)** with **Claude Code** signed in. **Codex** is optional: the Medic uses it first,
  and the checker and weekly security fall back to it between Fable and Opus. The **Cursor CLI** is optional
  too: no station uses it until you add a `cursor:` entry to a chain (step 5).
- **A GitHub repository you own**, and the GitHub CLI signed in: `gh auth login`.
- **`jq`, `git` and `python3`**: `brew install jq gh`. Add `ffmpeg` if QA should attach video, and [tart](https://tart.run) for the QA guest.
- **A check script** that builds and tests your project (step 6). The factory uses it instead of CI.

The `orca` command ships inside the app. If it is not on your `PATH`, use
`/Applications/Orca.app/Contents/Resources/bin/orca`.

## 1. Install the factory into your repository

```sh
# ~/orca-bot-factory below is your local clone of this repository (its main holds the reviewed code): use its real path.
# Use the factory only from such a clone. Read every change before you pull it: everything in it runs on your machine as you.
~/orca-bot-factory/install.sh --line dev /path/to/your-repo
cd /path/to/your-repo
```

This creates `factory/`: the engine and dev line scripts in `factory/bin`, their tests in `factory/tests`, and the
line's playbook, stations, role notes and a new `config.sh`. To update later, once `factory/` is pushed, run
`~/orca-bot-factory/update.sh /path/to/your-repo` or press **Update** in the panel: it commits the new version to `origin/<base>`,
where the bots run it from. Scripts, tests and files you have not edited are replaced; your edited files are kept and named.

## 2. Point it at your repository

`install.sh` fills `FACTORY_REPO`, `FACTORY_OWNER`, `FACTORY_BASE` and `FACTORY_MAIN_CHECKOUT` from your
repository. Check them, and edit the rest of `factory/config.sh`:

| Setting | What to put |
|---|---|
| `FACTORY_REPO` | `owner/repo` on GitHub |
| `FACTORY_OWNER` | your GitHub user or organisation (it owns the Project board) |
| `FACTORY_BASE` | the branch PRs merge into, usually `main` |
| `FACTORY_MAIN_CHECKOUT` | the absolute path of this checkout |
| `FACTORY_PROJECT_TITLE` | the name of the GitHub Project board to create |
| `FACTORY_APP` | the app QA records (an app name, or `pid:N`) |
| `FACTORY_MAX_ROUNDS` | how many times a PR may be sent back before it needs you (default 2) |
| `FACTORY_LIAISON_ISSUE` | the number of the issue Jared uses to talk with a marketing team; leave it empty if you have none (the liaison stations are off in `stations.tsv`) |
| `FACTORY_PROTECTED_PATHS` | paths no bot may change without you: the factory, the gate, CI, and the files an agent or your editor loads by itself (`AGENTS.md`, `CLAUDE.md`, `.claude/`, `.codex/`, `.cursor/`, `.cursorrules`, `.agents/`, `.vscode/`, `.mcp.json`). A path is matched from the repository's root, letter case is ignored, and an entry may be a pattern such as `config/*.yml`. A pull request of 3000 files or more always needs you, because GitHub lists no more. Add your own; never shorten it |
| `FACTORY_PROTECT_ADMINS` | `0` leaves you (and so the bots, who use your `gh` login) free to push to the base branch; set `1` once setup is done, so GitHub itself refuses it |
| `FACTORY_EVIDENCE_PUBLIC` | `0` (default): QA screen captures are pushed only to a private repository; `1` allows a public one |
| `FACTORY_DISK_SWEEP_WORKSPACES` | `0` (default): the disk sweep never removes your own Orca workspaces or their build folders; `1` lets it |
| `FACTORY_BUDGET` | a weekly token budget, for example `all=1.5B builder-*=600M`; empty means no limit on what the bots spend |
| `FACTORY_TZ` | the time zone of the schedule in `stations.tsv`. The file ships with `Asia/Ho_Chi_Minh`: set yours |
| `FACTORY_CHAT_LANGUAGE` | the language of the bots' chat summaries; everything in the repo stays English |
| `FACTORY_SHARED_TARGET` | a build folder every worktree shares (`target` for Rust); empty for none |
| `FACTORY_LEASE_TTL` | minutes before a stuck station run is freed, per station glob |

## 3. Set up GitHub

```sh
gh auth refresh -s project          # the board needs the project scope
factory/bin/setup-github.sh
```

This creates the labels (`factory:ready`, `factory:check`, `design:ok`, `size:chore|small|large`,
`risk:*`…), a GitHub Project with a **Stage** field, and a pinned digest issue. It writes the IDs to
`project.env` in the shared state folder `.git/factory/` (never in a branch, so no PR can change it).
Last, it protects the base branch on GitHub (`protect-branch.sh`): a change reaches it only through a PR
whose head has a green `factory/checks` (no approvals needed, the Shipper merges), with no force-push or
deletion. Admins are exempt, so you can still push straight to the branch; the bots use your `gh`
account, so the exemption covers them too, and only the playbook keeps them on PRs.
`FACTORY_PROTECT_ADMINS=1` binds admins as well (your own changes then go through a PR and
`factory/bin/gate.sh`); `FACTORY_PROTECT_BRANCH=0` skips protection.
A private repository on GitHub Free cannot be protected: setup warns and goes on.
It is safe to run again. Moving a board from the older review/QA flow: `factory/bin/switch-lean.sh`
prints what it would change, `--apply` does it.

## 4. Create the bots

The team is nine Orca bots. Bots live in `~/.orca/bots/<name>` and serve every project on the machine,
so you create them once.

| Bot | Role | Folder in this repo |
|---|---|---|
| Monica | Navigator and **coordinator**: the bot you talk to; shapes issues and gets work to the others | `bots/monicai` |
| Richard | Architect | `bots/richard` |
| Gavin | Design lead | `bots/gavin` |
| Erlich | Designer | `bots/erlich` |
| Dinesh | Builder | `bots/dinesh` |
| Gilfoyle | Checker (one check per PR) and weekly security | `bots/gilfoyle` |
| Big Head | QA (the older review/QA flow; idle in the lean flow) | `bots/big-head` |
| Laurie | Ship, release, digest, medic, pipeline improver | `bots/laurie` |
| Jared | Dev ↔ marketing liaison | `bots/jared` |

1. Create each bot in Orca with exactly that name. You can ask any Orca bot to "create a bot named
   Dinesh for building code"; it shows a card, and the bot exists once you press **Create bot**.
2. `orca bot list` shows where each one lives. Copy its soul over the one Orca wrote, and add its
   avatar if you like:

   ```sh
   cp ~/orca-bot-factory/bots/dinesh/SOUL.md ~/.orca/bots/dinesh/SOUL.md
   ```

   The bot names and Monica's folder (`monicai`) must match what `orca bot list` shows. Other
   factory scripts and the station table refer to bots by name.
3. For each bot that runs on Claude, copy [`bots/claude-settings.json`](../bots/claude-settings.json)
   to `<bot home>/.claude/settings.json` and edit it. Every model call of a run starts by loading the
   bot's plugins, MCP tools, skills, CLAUDE.md files and memory, and then re-reads all of it on every
   later call, so whatever a station never uses is paid for many times per run. The template turns
   plugins off (list yours), denies the subagents, tools and MCP servers a station never needs (keep
   `Explore`, which RUN.md uses), excludes your personal `CLAUDE.md` (put its real path), turns off auto
   memory and Claude in Chrome, sends subagents to Haiku, caps tool output, and compacts long sessions
   at 120k tokens. The plugin and MCP names in it are examples: add every MCP server and connector you
   have (mail, drive, calendar, browser, chat) to `deny`, so a bot that reads a hostile issue cannot
   reach them. It also denies reading your SSH, cloud, GitHub and GPG credentials through the file
   tools and a few commands no bot needs (`gh auth token`, `gh pr merge`, `security`). These rules are a
   second line only: a bot runs shell commands as you, so they do not replace a private repository and
   your own approval of what gets merged.
4. For each bot that runs on Cursor, copy [`bots/cursor-cli.json`](../bots/cursor-cli.json) to
   `<bot home>/.cursor/cli.json`, with `/Users/<you>` replaced by your home folder. It holds the same
   deny rules in Cursor's form, and a rule against every MCP tool. The README's
   [step 4](../README.md#4-give-each-bot-its-safety-settings) has the commands and a harmless test to run
   first. Put every rule the bot needs in this file: we have not tested whether Cursor still uses the deny
   list in `~/.cursor/cli-config.json` when a folder has its own file. The file is not a sandbox, see
   [what the safety files block and what they do not](../README.md#what-the-safety-files-block-and-what-they-do-not).

## 5. Choose the models

Every scheduled job is one row of `factory/stations.tsv`: which bot runs it, on which schedule, with
which models, and which script decides whether there is work at all. The `chain` column lists models
in order of preference: `fable:claude-fable-5-2,codex:gpt-6.3-astra,opus:opus` means Fable, then GPT
through Codex when Fable is out of limit, then Opus. **Without Codex, remove the `codex:` entries.**
A chain may be a single model. A chain of `script:-` runs no model at all: the tick starts the script
named in the `task` column (the dev line's `ship` and `digest`). The dev line's defaults: builds on
Opus (`size:large`, effort medium) and Sonnet; `check` on Fable → GPT → Opus for large PRs and
`check-small` on Sonnet → Opus for small ones; `factory/bin/squeeze.sh` lets Haiku shorten long logs.

### Optional: the Cursor CLI

The `cursor` label runs a station on the Cursor CLI: `cursor:auto` starts the run with Orca's `cursor`
agent and Cursor's Auto, which chooses the model. Use it as a second pool for when the Claude account is at its limit
(`opus:opus,cursor:auto`), or first in a chain (`cursor:auto,sonnet:sonnet`).

1. Install the Cursor CLI with Cursor's installer, from [cursor.com](https://cursor.com). It puts one
   program in `~/.local/bin` under two names: `agent`, the command you type, and `cursor-agent`, the name
   Orca uses. Sign in with `agent login` and check with `agent status`. `orca agent installed` must list
   `cursor`. Another tool, the Grok CLI, can also install a command named `agent`. Cursor's
   `agent --version` prints a date-style version such as `2026.12.23-045d656`.
2. Give each bot that will run on Cursor its `.cursor/cli.json` (step 4) and test it.
3. Add `cursor:<model>` to the chains you want (in `stations.tsv` or in the Team panel), commit and
   merge `factory/`. The model is `auto` or an id from the first column of
   `orca agent models --agent cursor`, for example `grok-4.7`. On a Free Cursor plan only `auto` works.

Before each run the tick asks `factory/bin/cursor-limited.sh` whether Cursor can take it. When Cursor is
skipped, the station uses the next entry in its chain:

| Answer | Exit code | When | What happens |
|---|---|---|---|
| Yes | 1 | none of the cases below | Cursor runs |
| Out | 0 | the last finished turn of a terminal or editor session (`~/.cursor/projects`) ended with a usage-limit or sign-in error | no new Cursor run. A Cursor run that is already going is ended and its work goes to the next entry in the chain, the same as for a Claude limit |
| Rest | 4 | `cursor-agent` is not found (Cursor's `agent` alone is not enough, because Orca starts it as `cursor-agent`), or `FACTORY_CURSOR_ACP_FAILS` bot runs in a row failed | no new Cursor run. A Cursor run that is already going is left alone |
| Auto only | 3 | a terminal session in a bot's folder ended with "Named models unavailable" (the Free plan) | only `cursor:auto` runs (`cursor:default` means the same) |

- **How long:** `FACTORY_CODEX_PROBE_MIN` minutes (60) after the error or the newest failed run. Then every due
  Cursor station is tried again. If those runs fail, Cursor rests again. A missing CLI rests until you install
  it: run Cursor's installer again to get both names.
- **Failed bot runs:** Cursor stores bot runs in `~/.cursor/acp-sessions`. A failed one leaves an empty answer
  and no reason, so one failure alone is ignored. Runs that failed for another reason than a limit count too.
- **Whose runs count:** a failed run counts only when it ran in a bot's folder (`~/.orca/bots/<bot>`). Your own
  Orca chats with Cursor never make it rest. A newer answered Cursor session ends the wait early, also when it
  is your own.

| Setting (`config.sh`) | What it is |
|---|---|
| `FACTORY_CURSOR_ACP_FAILS` | how many failed bot runs in a row make Cursor rest (default 2) |
| `FACTORY_CURSOR_LIMIT_RE` | a pattern (Python, letter case ignored) that replaces the built-in one for "Cursor is out" in terminal and editor sessions. We do not know Cursor's exact words for a used-up plan, so set it if a limit goes unseen |
| `FACTORY_ALARM_AGENT`, `FACTORY_ALARM_MODEL` | the agent and model of the two alarm runs (`· Nhịp` and `Watch:`), `claude` and `sonnet` by default. Set `cursor` and `auto` to move them, then run `factory/bin/setup-bots.sh` |

What Cursor support does not cover:

- **Token counts.** Cursor writes none to disk, so Bot Metrics lists Cursor runs without token figures and
  `FACTORY_BUDGET` does not see them.
- **Claude Code's own parts.** The designer bot needs Claude Design. `squeeze.sh` and the handoff after a
  pause use Claude Code.

### Optional: an Anthropic API key through OMP

When the Claude account hits its 5-hour or weekly limit, every `opus`, `sonnet`, `haiku` and `fable`
model stops. The `omp` label keeps a station going on an Anthropic API key instead: the run goes to
[OMP](https://github.com/can1357/oh-my-pi) (the agent Orca ships as "OMP") with
`--model anthropic/<model id>`, billed per token, and the tick never counts it as limited. Put it last
in a chain so it only runs when Claude is out, for example `opus:opus,omp:anthropic/claude-opus-5-5`.

1. Create a key at [platform.claude.com](https://platform.claude.com/settings/keys) (set a spend limit
   on the workspace, since bots can spend a lot).
2. Give the key to OMP only, so Claude Code keeps using your subscription. Either put it in OMP's own
   env file:
   ```sh
   mkdir -p ~/.omp && touch ~/.omp/.env && chmod 600 ~/.omp/.env
   open -e ~/.omp/.env   # add the line ANTHROPIC_API_KEY=sk-ant-... in the editor (typed into a command, the key would stay in your shell history)
   ```
   or add `ANTHROPIC_API_KEY` to OMP's environment in Orca: **Settings → Agents → OMP**. Do **not**
   export it in your shell profile or Claude Code's environment: Claude Code would then bill every Claude
   bot to the key instead of the subscription. An OMP Anthropic login (`/login anthropic`) outranks the key;
   log out of it if you want OMP on the key.
3. Check it: `omp models anthropic` lists the models, and
   `omp -p --model anthropic/claude-opus-5-5 "say ok"` answers.
4. Add `omp:anthropic/<model>` to the chains you want (in `stations.tsv` or in the Team panel), commit
   and merge `factory/`.

## 6. Adapt it to your project

These parts are written for Puff. Change them to fit your repo:

- **`tools/dev/verify.sh`**: `factory/bin/gate.sh` runs this script on every PR, instead of CI. Create
  it in your repo so that it builds, tests and exits non-zero on failure.
- **`factory/bin/run-app.sh`**: starts the app for real use. **`factory/bin/ship-release.sh`**: Puff's
  release per milestone (export, sign and notarize, push to itch.io with butler, smoke in the QA
  guest, roll back on a red smoke); set `FACTORY_ITCH_TARGET`, `FACTORY_NOTARY_PROFILE` and
  `FACTORY_RELEASE_AUTH_ENDPOINT`, replace the steps with yours, or remove the `release` row from
  `stations.tsv`.
- **The QA guest** (`factory/bin/vm.sh`, `factory/vm/build-image.sh`): a macOS 27 tart VM where the
  checker runs each design's E2E steps. Set `FACTORY_VM_IMAGE`, `FACTORY_VM_PROCESSES` and
  `FACTORY_VM_APP_DATA`, adapt the app path and log, or check without a guest.
- **`factory/PLAYBOOK.md`** and **`factory/roles/`**: the process and each role's project notes.
  Replace Puff's specifics (the `GOALS.md` path, the architecture list, design-system links) with
  yours.
- **Files the playbook expects in your repo:** an `AGENTS.md` at the root (bots read it first), an
  issue template at `.github/ISSUE_TEMPLATE/factory.md`, and your product goals in
  `docs/product/GOALS.md`.

Then check the scripts:

```sh
for t in factory/tests/*-test.sh; do bash "$t" >/dev/null || echo "FAILED: $t"; done
```

Commit `factory/` and the files above to your default branch. Station runs work in fresh worktrees
of that branch.

## 7. Start the schedule

```sh
factory/bin/setup-bots.sh
orca automations list                # shows "<repo> · Nhịp"
```

This creates one automation, **Nhịp**, on Laurie, running every 5 minutes. Each tick, its precheck
(`.git/factory/bin/nhip.sh`, which moves the factory's own worktree `<repo>-wt/factory-live` to the
newest base branch and runs its `factory/bin/tick.sh`, so merged factory fixes are live at once) looks at the rows of `stations.tsv` whose time has come. For each station it
runs the station's own work check, and starts a run on the first model in the chain that still has
limit. When there is no work, no model runs, so an idle factory costs nothing. Run the script again
after you edit `stations.tsv`.

It also creates **Watch: <repo> Nhịp switched off** (every 30 minutes, 8:00 to 22:00). If Nhịp's own
automation is switched off or deleted, nothing inside the factory can say so; the watch tells you once in
Laurie's chat, after two looks in a row. It uses no model tokens while Nhịp is on. Its script is
`factory/bin/nhip-watch.sh`; the copy that runs is in `~/.orca/factory-watch/<repo>/`, and running
`setup-bots.sh` again after an update refreshes it.

## 8. Give it work

Talk to **Monica** in Orca about what you want. She asks what it is for, writes a design for each
small issue (size, "Done when", the E2E steps, milestone), and sends you the waiting designs in one
batch. You approve a design with `design:ok`; from then on the pipeline runs by itself:

```
idea → design → (design:ok) → ready → building → check → approved → merged → released per milestone
```

One check per PR, its depth set by the size: `size:chore` gate only, `size:small` gate + E2E in the QA
guest, `size:large` gate + code read + E2E. Two failed check rounds park a PR (`factory:parked`), which
blocks nothing. Every evening the digest issue sums up the day (read only); a stuck report and a
triage run keep milestones and ETAs current.

## 9. Watch it and see what it costs

Install **[Bot Metrics](https://github.com/abhishekthakur7/orca-bot-metrics)**, the companion Orca
plugin:

```sh
orca plugin install /path/to/orca-bot-metrics          # your local clone of the reviewed copy, never owner/repo; then again with --approve <fingerprint>
orca plugin list                                       # shows the plugin's key
orca plugin open <plugin-key> --panel bot-metrics
```

Its **Canvas** follows every issue and PR through the stages above, live, from the factory's run log.
**Optimize** ranks what to change to spend fewer tokens, and **Did it work?** checks each change you
make.

## Day to day

| To… | Do |
|---|---|
| Pause everything | `touch "$(git rev-parse --git-common-dir)/factory/nhip/paused"`, or turn Nhịp off in Orca (the watch reminds you once) |
| Resume | remove that `paused` file |
| See what ran | `$(git rev-parse --git-common-dir)/factory/runs.jsonl` ([bot run log standard](../engine/spec/README.md)), or Bot Metrics |
| See script errors | `$(git rev-parse --git-common-dir)/factory/logs/errors.log` |
| Send feedback to the improver | label an issue `factory:feedback`, or tell Monica |
| Lend QA the real mouse for one run | label the PR `qa:mouse-ok` |

## When something is off

- **Nothing runs:** check that Nhịp is on (`orca automations list`) and that the `paused` file is
  gone, then read `factory/nhip/error.log` in the git common dir.
- **A label command fails with a Projects (classic) error:** use `factory/bin/label.sh`, not
  `gh pr edit`.
- **The disk fills up:** each run deletes its worktree when it finishes, and old `bot-*` worktrees are
  swept after `FACTORY_WT_MAX_AGE_HOURS`. Shared build folders are capped by `FACTORY_TARGET_MAX_GB`.
- **A model is out of limit:** the chain in `stations.tsv` moves to the next model on its own.

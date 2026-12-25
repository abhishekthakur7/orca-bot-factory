<p align="center"><img src="docs/images/hero.jpg" alt="Orca Bot Factory" width="100%"></p>

# Orca Bot Factory

A bot team that builds a real product on its own: a pipeline of [Orca](https://orca.dev) bots that picks up GitHub issues, builds them, checks each PR once, ships, and releases per milestone, with the owner only approving designs.

It runs a small macOS desktop-companion app (Puff). The dev line's playbook, stations and role notes come from that project, so read them and adapt them.

## Watch it run

The [Bot Metrics](https://github.com/ngoclinh93qt/orca-bot-metrics) plugin draws the factory live: each stage with its issues and PRs, the moves the run log shows (sent back in orange, waiting on a person in red), each bot at the stage it is working in, and every run on a timeline you can scrub back through.

<img src="docs/images/canvas.jpg" alt="Bot canvas of the factory building Puff" width="100%">

## This copy: reviewed, for private use, never published

This is a reviewed copy of the upstream project, for private use. **It is used only from a local clone of this
repository, and it is never published:** it has no version tags (the upstream ones were removed and none are cut) and
it is not listed in any plugin directory. `install.sh`, `update.sh` and `orca plugin install <folder>` all run from
that clone.

- **Never install it by name** (`orca plugin install <owner>/<repo>`), by Git URL or from a share link. Orca then
  fetches whatever GitHub holds at that moment (the newest version tag, or the default branch when there is none),
  not the folder you read, and the upstream name gives the upstream code from before the review.
- **To update:** change the clone (or pull this repository's `main`), read what changed, then run `update.sh` for each
  product repository and the plugin install commands again.
- **Do not sync with upstream unread.** GitHub's "Sync fork" button and `git pull upstream` bring in code nobody here
  has read, and everything in this repository runs on your machine as you, with no sandbox.

It differs from upstream in these ways:

- **Nothing installs or updates itself from the network.** The plugin does not update a repository's factory by itself, and
  the docs install from this local folder.
- **Off until you turn them on:** the `release` station (publishes a build to the public) and the two `liaison` stations
  (feed comments anyone can write to a model) are commented out in `lines/dev/stations.tsv`; the disk sweep leaves your own
  Orca workspaces alone (`FACTORY_DISK_SWEEP_WORKSPACES=0`); screen captures are published only to a private repository
  (`FACTORY_EVIDENCE_PUBLIC=0`).
- **Harder to trick:** a verdict mark counts only when your own `gh` account wrote it; a `size:chore` label no longer merges a
  change to a protected path; the agents' instruction files (`AGENTS.md`, `CLAUDE.md`, `.claude/`, `.codex/`, `.mcp.json`) are
  protected paths; every push goes through the secret scan; bots are told to treat what they read as data and to tell you
  about a security problem directly, not in a public issue.

What no change here can remove: the bots run as you, with your `gh` login and your files, with no sandbox, and whatever
is merged into the base branch of the product repository runs on this Mac within five minutes. Use a private repository,
keep `design:ok` and the protected paths in your own hands, and set a token budget (`FACTORY_BUDGET`).

## Who you talk to

You only need to talk to **Monica, the coordinator**. Tell Monica what you want in Orca. Monica questions it, writes
the design, brings in the design bots or the architect when it needs them, and sends you the design to approve. Once
you say yes, the issue is `ready` and the scheduler starts each next bot by itself: build, check, ship, release.

You can still look in on anyone. Open a bot's own chat to ask what it did or to ask for a change. The bot
passes a product change to Monica, who shapes it into an issue, so it gets the same design, your yes and the same check.

| Bot | Job |
|---|---|
| **Monica** (coordinator) | Navigator: turns your ideas into designs and issues, sorts new issues, reports what is stuck |
| Richard | Architect: decides how a change fits the system, checks codebase health |
| Gavin | Design lead: briefs and critiques designs |
| Erlich | Designer: builds the design options and picks one |
| Dinesh | Builder: turns a ready issue into a tested PR |
| Gilfoyle | Checker: checks each PR once, audits security weekly |
| Big Head | QA: tries the built app like a user (idle in the lean flow) |
| Laurie | Ship, release and operations: merges, releases, handles incidents, improves the factory |
| Jared | Marketing liaison: turns shipped work into updates, and feedback into ideas |

The **Team** panel shows the same: each bot's job beside its name, and which one is the coordinator.

## What is here

The repo has an **engine** shared by every line of work, and **lines**, each a process for one kind of work.
`install.sh` puts one engine and one line into your repository as `factory/`.

- `engine/`: "Nhịp" (`bin/tick.sh`, started by the launcher `bin/nhip.sh` from the newest base branch), one Orca
  automation every 5 minutes that dispatches each station from `stations.tsv`, with leases, model fallback when a
  model or the whole Claude account hits its limit (`claude-limited.sh`, `fable-limited.sh`, `codex-limited.sh`),
  script stations that run no model (`script:-`), an optional weekly token budget per station read from Bot Metrics
  (`budget.sh`), and no model tokens spent when there is no work. Also run
  worktrees with a shared build pool (`build-slot.sh`), cleanup and the disk sweep, the run log, stage labels,
  the artifact store (`artifact.sh`), `solo.sh` (two stations that must not run at once), `squeeze.sh` (Haiku
  shortens long output before a bot reads it), `brief.sh`, which prints only what a station needs to read, and `handoff.sh`, which lets a run that resumes after a long
  pause stop and leave a note for a fresh run (off by default).
  `engine/RUN.md` is what a bot does in one scheduled run.
- `lines/dev/`: the software line, in its lean flow: `idea → design → (owner: design:ok) → ready → building →
  check → approved → merged`, then a release per milestone. Each design fixes a size (`size:chore|small|large`)
  that sets the builder (Sonnet or Opus) and how deep the one check goes (gate, + E2E in a macOS QA guest,
  + code read). At most `FACTORY_WIP_PRS` PRs in flight; two failed checks park a PR. Its `PLAYBOOK.md` (one
  section per station), `stations.tsv`, `config.sh`, role notes, and the bookkeeping scripts (claim, gate,
  verdict, ship, release, milestones/ETA and the stuck report...). Scripts keep the books, agents do the thinking.
  `CHANGELOG.md` and `changelog/` say why each rule exists. A marketing line is planned.
- `bots/<name>/SOUL.md`: who each bot is (Monica navigator and coordinator, Dinesh builder, Gilfoyle checker and security,
  Big Head QA, Laurie ship, release and operations, Richard architect, Erlich and Gavin design, Jared liaison).
  `bots/claude-settings.json`: a lean `.claude/settings.json` for each Claude bot (fewer plugins, tools and MCP
  servers loaded into every call; see [docs/INSTALL.md](docs/INSTALL.md), step 4).
- `skill/orca-bot-factory/`: a skill that lets your agent install, run and fix the factory, or start a new line.
- `install.sh` and `test.sh`: install a line into a repo; run every test of every line.

## Set it up

```sh
git clone <url of this repository> ~/orca-bot-factory          # once; main holds the reviewed code. Never pull upstream into it unread
~/orca-bot-factory/install.sh --line dev /path/to/your-repo   # then edit factory/config.sh and stations.tsv
cd /path/to/your-repo
gh auth refresh -s project && factory/bin/setup-github.sh      # labels, board, digest issue, branch protection
# create the nine bots in Orca, copy their souls and claude-settings.json from bots/
factory/bin/setup-bots.sh                                      # one scheduler, every 5 minutes
```

To update a factory that is already pushed, run `~/orca-bot-factory/update.sh /path/to/your-repo` (or press **Update** in
the panel): it makes one commit that touches only `factory/` on `origin/<base>`, and the bots use it within 5 minutes. When the
branch does not take the push, it opens a pull request instead. Scripts and tests are replaced, and so are the playbook, roles
and stations you have not edited; files you edited and `config.sh` are kept and named.

Needs macOS, Orca with Claude Code (Codex optional), `gh`, `jq` and a script that builds and tests
your project. **The step-by-step guide, including what to adapt from Puff to your project, is in
[docs/INSTALL.md](docs/INSTALL.md).** To let your agent do it, copy `skill/orca-bot-factory` into its skills
folder (for Claude Code, `~/.claude/skills/`).

## Set it up from Orca (plugin, preview)

This repository is also an Orca plugin, **Bot Factory**: a panel that walks the same setup in six
steps, for a repository Orca already knows.

1. **This machine**: gh (signed in), jq, git, Python 3, the Orca CLI, Claude Code or Codex.
2. **Install**: runs `install.sh` for the line you pick, and lists what the dev line still needs.
   After an update of the plugin, a notification says the repository can follow: press **Update** once you have read
   the new version. A repository never updates by itself.
3. **Configure and test**: edit `factory/config.sh` and `factory/stations.tsv` in place (the station
   table is checked before it is saved), then run every factory test.
4. **The bot team**: which of the nine bots Orca has, and which still need their factory soul. Orca
   lets only you create bots, so the panel gives you a prompt to paste into any bot's chat: it offers
   one card per missing bot, and you press **Create bot** on each. **Apply souls** then writes each
   bot's SOUL.md (the one it replaces is kept: SOUL.orig.md the first time, SOUL.<time>.bak.md after that).
5. **GitHub**: `setup-github.sh` (labels, board, digest issue, and branch protection on the base branch: a PR with a green gate, no force-push; set `FACTORY_PROTECT_BRANCH=0` in `config.sh` to skip).
6. **Go live**: once `factory/` is committed and pushed, `setup-bots.sh` creates the one Nhịp
   automation, and a watch that tells you if Nhịp is ever switched off. **Pause** and **Resume** stop
   and restart dispatching.

A second panel, **Bot Factory · Team**, shows the whole team at once and is its editor: one row per bot (its face, role
and whether Orca has it with its factory soul), one column per stage of the workflow, and in each cell the bot's
stations with their schedule in words, "when there is work" for stations with a precheck, and the model chain they fall
back through. A strip below shows when each scheduled station runs in the day; the safety limits in `factory/config.sh`
(rounds, protected paths, how many PRs and runs at once) are shown but not edited.

Everything on the board can be changed, then saved at once:

- **Bots**: add a bot, rename it (its stations move with it), change its role and purpose, reorder or remove it (with
  its stations). A new bot still has to be created in Orca under the same name (the setup panel, step 4).
- **Columns**: rename a column, change its note and color, move it left or right, add one or remove one.
- **Stations**: add one in any cell (`+ station`), drag it to another bot or column, duplicate or remove it, and change
  every field of its row: name, key, bot, schedule, model chain, effort, precheck, PLAYBOOK section, task, grace, or
  turn it into a script station.
- **Agents**: each model in a station's chain says which agent runs it: **Claude Code** (the Claude account, stops at
  its 5-hour/weekly limit), **OMP** (Claude on your Anthropic API key, billed per token and never limited) or **Codex**.
  **Default agent** picks which one runs first (Claude Code is recommended and shown as chosen until the stations have
  one default; a choice already in `stations.tsv` is shown as it is, and an update of the factory keeps that table), for one station (its drawer), one bot (the bot's drawer: all its
  stations) or every bot (above the board). Between Claude Code and OMP the model keeps its tier (`opus:opus` ⇄
  `omp:anthropic/claude-opus-5-5`); the other models stay as fallbacks, so switching back undoes it.
- **Chat model**: the bot's drawer also sets the model and effort Orca uses when you chat with that bot
  (`orca bot set`). It applies at once, without **Review & save**, and is separate from its stations, which keep the
  models set on them. Orca has no command that reads the current value, so the drawer shows what was last set there.
  To change the agent a bot chats on (Claude Code, Codex…), use the picker in its Home Chat.

Nothing else is written until **Review & save**: it runs the same checks as step 3 (each bot in the team, model labels the
factory knows, 5-field schedules, prechecks in `factory/bin`, unique keys), shows the line-by-line change to
`factory/stations.tsv` and `factory/team.json` (the team, the columns and which column a station sits in), and is
refused if either file changed since you opened it. **Save and apply now** writes both files and hands the table to
the running scheduler: Nhịp runs `factory/` from `origin/<base>`, so the saved table also goes to
`<git dir>/factory/live/stations.tsv`, which `tick.sh` uses from its next tick (within 5 minutes). Once main has the
same table the copy is dropped; if main's table moves on first, main wins and the copy is dropped. Commit `factory/`
and merge it to keep the change. Bot Metrics' canvas opens this panel, on one bot when you click its name.

<img src="docs/images/team.jpg" alt="The Team panel: a row per bot, its stations under each stage with their schedule and model chain, and the day's schedule below" width="100%">

The plugin also tells you when something waits for you, with its panels closed. Every 10 minutes it reads each project's
`.git/factory/board.json` and shows a notification for a `ready` issue that no lane can claim without your `design:ok`
(or a size label), and for stuck work: parked, too many send-backs, `needs-human` for a day, or no progress in its
stage. Each item is told once, and again only if it was cleared and came back. The status bar shows how many items wait;
press it for the list. The board is as fresh as the factory's stuck check (hourly from 8:40 to 23:40), and one older
than a day is ignored.

```sh
orca plugin install /path/to/orca-bot-factory          # your local clone; then again with --approve <fingerprint>
orca plugin list                                       # shows the plugin's key
orca plugin open <plugin-key> --panel bot-factory
orca plugin open <plugin-key> --panel team
```

Always install from the local clone, never by `owner/repo`: this copy is not published and has no version tags, and
by name Orca fetches whatever GitHub holds at that moment, not the folder you read. The plugin is a
`trusted-worker`: an ordinary process with no sandbox that runs this repository's
scripts on your machine as you, with everything your account can reach, whatever its manifest lists. It
creates nothing in Orca or on GitHub until you press a button. Its code is in `plugin/`; run its tests
with `orca plugin test .`.

## Companion: Bot Metrics

A bot team spends a lot of tokens. **[Bot Metrics](https://github.com/ngoclinh93qt/orca-bot-metrics)**
is the Orca plugin made alongside this factory. It shows what each bot and station costs, where those
tokens go, a live canvas of the pipeline, and a ranked list of what to change. The factory's run log
feeds it, so it needs no setup.

```sh
orca plugin install /path/to/orca-bot-metrics          # your local clone of the reviewed copy; then again with --approve <fingerprint>
```

<a href="https://github.com/ngoclinh93qt/orca-bot-metrics"><img src="docs/images/bot-metrics.jpg" alt="Bot Metrics" width="100%"></a>

## Roadmap

Proposals open for discussion. Comment on the issue before starting a PR.

- [x] [Make the hard rules hard with branch protection](https://github.com/ngoclinh93qt/orca-bot-factory/issues/2)
- [x] [A weekly token budget per station](https://github.com/ngoclinh93qt/orca-bot-factory/issues/3)
- [x] [Builders push checkpoints during long builds](https://github.com/ngoclinh93qt/orca-bot-factory/issues/4)
- [x] [Hand off instead of resuming after a long pause](https://github.com/ngoclinh93qt/orca-bot-factory/issues/5)
- [x] [Run a station as a Claude Code Projects thread (spike)](https://github.com/ngoclinh93qt/orca-bot-factory/issues/6): findings in [docs/projects-thread-spike.md](docs/projects-thread-spike.md), not wired in

## License

MIT. See [LICENSE](LICENSE).

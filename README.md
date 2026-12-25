<p align="center"><img src="docs/images/hero.jpg" alt="Orca Bot Factory" width="100%"></p>

# Orca Bot Factory

A team of nine [Orca](https://orca.dev) bots that builds your product from GitHub issues. You say what you want and
approve each design. The bots build it, check each pull request once, merge it and report what happened.

- **You talk to one bot.** Monica turns your idea into a design and an issue.
- **You approve each design** with the `design:ok` label. Nothing is built before that.
- **A scheduler does the rest.** Every 5 minutes it starts the bots that have work. When there is no work, no model
  runs and nothing is spent.

<img src="docs/images/canvas.jpg" alt="The factory at work, drawn by Bot Metrics: each stage with its issues and pull requests" width="100%">

**On this page:** [Before you start](#before-you-start) · [Install](#install) ·
[Claude Code and Cursor](#claude-code-and-cursor) · [Daily use](#daily-use) · [Update](#update) · [Safety](#safety) ·
[The Team panel](#the-team-panel) · [Bot Metrics](#bot-metrics) · [What is in the repository](#what-is-in-the-repository) ·
[Tests](#tests)

## Before you start

| You need | How to get or check it |
|---|---|
| macOS | The scripts use macOS tools |
| Orca 1.4.248 or newer, with plugins on | `orca plugin system on` |
| Claude Code, signed in | `claude --version`. The bots run on it |
| The GitHub CLI, signed in | `gh auth login` |
| `jq`, `git` and `python3` | `brew install jq gh` |
| A GitHub repository you own | Use a private one, see [Safety](#safety). Add it to Orca as a project |
| A script that builds and tests your project | `tools/dev/verify.sh` in that repository. It must exit non-zero when something fails. The bots run it on every pull request, in place of CI |

If `orca` is not on your `PATH`, use `/Applications/Orca.app/Contents/Resources/bin/orca`.

## Install

Setup takes about an hour. Most of that is adapting the playbook to your project.

### 1. Get the code

```sh
git clone https://github.com/abhishekthakur7/orca-bot-factory.git ~/orca-bot-factory
```

Everything below runs from this folder, so keep it where it is.

### 2. Add the plugin to Orca

```sh
orca plugin install ~/orca-bot-factory
```

Orca installs nothing yet. It prints what the plugin may do and a fingerprint. Read that, then run the same command
with the fingerprint and open the panel:

```sh
orca plugin install ~/orca-bot-factory --approve <fingerprint>
orca plugin open local.bot-factory --panel bot-factory
```

`orca plugin list` shows the plugin's key if yours is not `local.bot-factory`.

### 3. Set up your repository in the panel

The **Bot Factory** panel has six steps. Each step has a button, and this table says what is left for you.

| Step | What the panel does | What you do |
|---|---|---|
| 1. This machine | Checks `gh`, `jq`, `git`, Python 3, the Orca CLI and Claude Code | Install whatever it reports missing |
| 2. Install | Puts the factory into your repository as the folder `factory/` | Add the files it lists as missing: `tools/dev/verify.sh`, `AGENTS.md` and `.github/ISSUE_TEMPLATE/factory.md` |
| 3. Configure and test | Lets you edit `factory/config.sh` and `factory/stations.tsv`, then runs the factory's tests | Make the changes under [Settings to change](#settings-to-change) |
| 4. The bot team | Shows which of the nine bots Orca has, and writes each bot's `SOUL.md` | Create the bots (only you can): paste the panel's prompt into any bot's chat, then press **Create bot** on each card. If Orca has no bot yet, create the first one in the app. Then press **Apply souls** |
| 5. GitHub | Creates the labels, the project board, the digest issue and the branch protection | Run `gh auth refresh -s project` in a terminal first. The board needs that permission |
| 6. Go live | Creates the scheduler (named "Nhịp") and a watch that tells you if the scheduler is ever switched off | Commit and push `factory/` to your base branch first |

**Apply souls** keeps the file it replaces: `SOUL.orig.md` the first time, `SOUL.<time>.bak.md` after that.

<details>
<summary><b>Prefer the terminal?</b> The same setup as commands</summary>

```sh
~/orca-bot-factory/install.sh --line dev /path/to/your-repo    # creates factory/
cd /path/to/your-repo
# edit factory/config.sh and factory/stations.tsv (see "Settings to change")
gh auth refresh -s project && factory/bin/setup-github.sh      # labels, board, digest issue, branch protection
# create the nine bots in Orca, then copy each soul:
#   cp ~/orca-bot-factory/bots/dinesh/SOUL.md ~/.orca/bots/dinesh/SOUL.md
git add factory && git commit -m "Add the bot factory" && git push
factory/bin/setup-bots.sh                                      # the scheduler, every 5 minutes
orca automations list                                          # shows "<repo> · Nhịp"
```

[docs/INSTALL.md](docs/INSTALL.md) explains every step.

</details>

#### Settings to change

In `factory/config.sh`:

| Setting | Set it to |
|---|---|
| `FACTORY_TZ` | Your time zone, for example `Europe/London`. The schedule runs in this zone, and the file ships with `Asia/Ho_Chi_Minh` |
| `FACTORY_CHAT_LANGUAGE` | The language the bots use in chat. Everything in the repository stays English |
| `FACTORY_BUDGET` | A weekly token budget, for example `all=1.5B`. Empty means no limit |
| `FACTORY_REPO`, `FACTORY_OWNER`, `FACTORY_BASE`, `FACTORY_MAIN_CHECKOUT` | The installer fills these in. Check them |

In `factory/stations.tsv`, where each row is one scheduled job:

- The `chain` column lists the models a station may use, in order. **If you do not use Codex, delete every `codex:…`
  entry** (the `check`, `security` and `medic` rows have one). The station then goes straight to its next model.
- Delete the rows of stations you do not want.

The `dev` line was written while building Puff, a small macOS desktop app, so `factory/PLAYBOOK.md`, `factory/roles/`
and a few scripts name Puff's tools. [docs/INSTALL.md](docs/INSTALL.md), step 6, lists what to change for your project,
and step 2 lists every setting.

### 4. Give each bot its Claude Code settings

`bots/claude-settings.json` is a template for each bot's Claude Code settings. It keeps the bots away from your
credentials, turns off tools a station never uses, and loads less into every model call, which saves tokens.

```sh
cp ~/orca-bot-factory/bots/claude-settings.json /tmp/bot-settings.json
open -e /tmp/bot-settings.json        # edit it once, see below
for b in monicai richard gavin erlich dinesh gilfoyle big-head laurie jared; do
  [ -d ~/.orca/bots/$b ] || { echo "no bot folder: $b (check 'orca bot list')"; continue; }
  mkdir -p ~/.orca/bots/$b/.claude && cp -n /tmp/bot-settings.json ~/.orca/bots/$b/.claude/settings.json
done
```

`cp -n` never overwrites a settings file a bot already has. The folder names are the ones `orca bot list` shows.

What to edit in the file:

- `claudeMdExcludes`: put the real path of your personal `CLAUDE.md`.
- `enabledPlugins`: list your own Claude Code plugins as `false`.
- `permissions.deny`: add every MCP server and connector you have (mail, drive, calendar, browser, chat), so a bot
  that reads a hostile issue cannot reach them.

### 5. Give it work

Open Monica's chat in Orca and say what you want. She asks what it is for, writes a design for each small issue and
sends you the designs that wait for you. Add the `design:ok` label to approve one. From there it runs by itself:

```
idea → design → (you: design:ok) → ready → building → check → approved → merged
```

## Claude Code and Cursor

| | Claude Code | Cursor |
|---|---|---|
| Runs the bots' scheduled work | Yes. `opus`, `sonnet`, `haiku` and `fable` in the `chain` column all use your Claude Code login | No. A station cannot be given to Cursor |
| The setup skill, for your own agent | Yes | Yes |
| Bot settings template (`bots/claude-settings.json`) | Yes | No |
| Tokens counted by [Bot Metrics](#bot-metrics) | Yes | No |

**The setup skill** lets your agent install the factory, change a station, pause the team or find out why nothing runs.
Copy it once:

```sh
mkdir -p ~/.claude/skills && cp -R ~/orca-bot-factory/skill/orca-bot-factory ~/.claude/skills/    # Claude Code
mkdir -p ~/.cursor/skills && cp -R ~/orca-bot-factory/skill/orca-bot-factory ~/.cursor/skills/    # Cursor
```

Then ask, in either one: "Use the orca-bot-factory skill to install the factory into /path/to/your-repo."

A station can also fall back to Codex, or to an Anthropic API key through OMP when your Claude account is at its
limit. [docs/INSTALL.md](docs/INSTALL.md), step 5, explains both.

## Daily use

You only need to talk to **Monica, the coordinator**. You can still open any bot's chat to ask what it did. A bot
passes a product change on to Monica, so it gets the same design, your approval and the same check.

| Bot | Job |
|---|---|
| **Monica** (coordinator) | Turns your ideas into designs and issues, sorts new issues, reports what is stuck |
| Richard | Architect: decides how a change fits the system, checks the health of the code |
| Gavin | Design lead: briefs and critiques designs |
| Erlich | Designer: builds the design options and picks one |
| Dinesh | Builder: turns a ready issue into a tested pull request |
| Gilfoyle | Checker: checks each pull request once, audits security weekly |
| Big Head | QA: tries the built app like a user (idle in the default flow) |
| Laurie | Merges, handles incidents, improves the factory |
| Jared | Marketing liaison (off by default) |

How much checking a pull request gets depends on the size its design gave it: `size:chore` runs your check script,
`size:small` adds an end-to-end test, `size:large` adds a code read. Two failed checks park a pull request, which
blocks nothing else.

| To | Do this |
|---|---|
| Pause everything | Press **Pause** in the panel, or `touch "$(git rev-parse --git-common-dir)/factory/nhip/paused"` |
| Resume | Press **Resume**, or delete that `paused` file |
| See what waits for you | The **Bot Factory** item in Orca's status bar. The plugin also notifies you about stuck work |
| See what ran | [Bot Metrics](#bot-metrics), or `$(git rev-parse --git-common-dir)/factory/runs.jsonl` |
| See script errors | `$(git rev-parse --git-common-dir)/factory/logs/errors.log` |
| Change who runs what, and when | [The Team panel](#the-team-panel) |

**Nothing runs?** Check that the scheduler is on (`orca automations list`), that the `paused` file is gone, then read
`factory/nhip/error.log` in the same folder as `runs.jsonl`.

## Update

1. Fetch the changes, read them, then pull:

   ```sh
   git -C ~/orca-bot-factory fetch
   git -C ~/orca-bot-factory log -p ..origin/main     # what changed
   git -C ~/orca-bot-factory pull
   ```
2. Update each repository that runs the factory: `~/orca-bot-factory/update.sh /path/to/your-repo`, or press **Update**
   in the panel.
3. Update the plugin: run the two `orca plugin install` commands from step 2 again.

`update.sh` makes one commit that touches only `factory/` on your base branch, and the bots use it within 5 minutes.
If the branch refuses the push, it opens a pull request. It replaces scripts, tests and the files you have not edited.
It keeps `config.sh` and every file you edited, and names them. A repository never updates by itself.

## Safety

The bots are not sandboxed, so read this before you go live.

- **The bots act as you.** They use your `gh` login and can read and change what your account can.
- **Merged code runs on your Mac.** The scheduler runs the factory from your base branch, so whatever is merged there
  runs on this machine within 5 minutes.
- **Use a private repository.** In a public one, anyone can write issue and comment text that the bots read.
- **Keep the approvals yours.** Only you add `design:ok`. `FACTORY_PROTECTED_PATHS` lists the paths no bot may change
  without you: the factory, your check script, CI and the agents' instruction files. Never shorten it.
- **Set `FACTORY_PROTECT_ADMINS=1`** in `factory/config.sh` once setup is done. GitHub then refuses a direct push to the
  base branch, also from the bots.
- **Set a budget** with `FACTORY_BUDGET`. Without one, nothing caps what the bots spend.
- **Install only from your clone.** Do not install the plugin by `owner/repo`, by Git URL or from a share link. Orca
  would then fetch whatever GitHub holds at that moment, not the folder you have read. The project has no version
  tags and is not listed in any plugin directory.
- **Read changes before you pull them.** Everything in this repository runs on your machine as you.

Off until you turn it on:

| What | How to turn it on |
|---|---|
| The `release` station, which publishes a build | Adapt `factory/bin/ship-release.sh` to your project, then remove the `#` from its row in `stations.tsv` |
| The two `liaison` stations, which give a model comments that anyone can write | Remove the `#` from their rows and set `FACTORY_LIAISON_ISSUE` |
| Publishing QA screen captures to a public repository | `FACTORY_EVIDENCE_PUBLIC=1` |
| Letting the disk sweep remove your own Orca workspaces | `FACTORY_DISK_SWEEP_WORKSPACES=1` |

The plugin is a `trusted-worker`: an ordinary process with no sandbox that runs this repository's scripts as you. It
creates nothing in Orca or on GitHub until you press a button.

## The Team panel

```sh
orca plugin open local.bot-factory --panel team
```

It shows the whole team at once: one row per bot, one column per stage, and in each cell the bot's stations with their
schedule in words and the models they fall back through.

<img src="docs/images/team.jpg" alt="The Team panel: a row per bot, its stations under each stage with their schedule and model chain, and the day's schedule below" width="100%">

You can change everything on the board and save it in one go:

- **Bots:** add, rename, reorder or remove a bot, and change its role and purpose. A new bot still has to be created
  in Orca under the same name.
- **Columns:** add, rename, recolor, move or remove a column.
- **Stations:** add one in any cell, drag it to another bot or column, duplicate or remove it, and change every field:
  name, schedule, models, effort, and more.
- **Chat model:** the model and effort Orca uses when you chat with a bot. This applies at once and is separate from
  the bot's stations.

Nothing is written until you press **Review & save**. It checks the table, shows the change line by line, then
**Save and apply now** writes `factory/stations.tsv` and `factory/team.json` and hands the table to the running
scheduler, which uses it within 5 minutes. Commit `factory/` and merge it to keep the change. The safety limits in
`factory/config.sh` are shown here but not edited.

## Bot Metrics

A bot team spends a lot of tokens. [Bot Metrics](https://github.com/abhishekthakur7/orca-bot-metrics) is the Orca
plugin made to go with this factory. It shows what each bot and station costs, where the tokens go, a live canvas of
the pipeline, and a ranked list of what to change. The factory's run log feeds it, so it needs no setup.

```sh
git clone https://github.com/abhishekthakur7/orca-bot-metrics.git ~/orca-bot-metrics
orca plugin install ~/orca-bot-metrics          # then again with --approve <fingerprint>
```

<a href="https://github.com/abhishekthakur7/orca-bot-metrics"><img src="docs/images/bot-metrics.jpg" alt="Bot Metrics" width="100%"></a>

## What is in the repository

`install.sh` puts one **engine** and one **line** into your repository as `factory/`.

| Path | What it is |
|---|---|
| `engine/` | The part every line shares: the scheduler (`bin/tick.sh`), one run per station at a time, model fallback when a model or the whole Claude account is at its limit, the run log, cleanup, and an optional weekly token budget. `engine/RUN.md` is what a bot does in one scheduled run |
| `lines/dev/` | The software line: its `PLAYBOOK.md` (one section per station), `stations.tsv`, `config.sh`, role notes and the scripts that keep the books (claim, check, merge, stuck report). Scripts keep the books and agents do the thinking |
| `bots/<name>/SOUL.md` | Who each bot is. `bots/claude-settings.json` is the settings template from step 4 |
| `plugin/` | The Orca plugin: the setup panel and the Team panel |
| `skill/orca-bot-factory/` | The setup skill for Claude Code and Cursor |
| `install.sh`, `update.sh`, `test.sh` | Install a line into a repository, update it, run every test |
| `docs/INSTALL.md` | The step-by-step guide with every setting |

## Tests

```sh
./test.sh                # every engine and line test, in a throwaway repository
orca plugin test .       # the plugin's tests
```

Three of the shell tests are known to fail on a Mac with its own bash and `git` from Homebrew:

| Test | Why it fails | Does it matter? |
|---|---|---|
| `claim-test` | Its sample issues were not brought up to date when the claim rules changed | No. The test is out of date, not the claim step |
| `gate-scan-test` | The test's stand-in for an old `git` is skipped, because the scripts put Homebrew first on `PATH` | No. Your `git` is new enough |
| `handoff-test` | macOS's own bash 3.2 writes a line to `logs/errors.log` for a failure the script already handles | Only that the error log can hold a line that is not an error |

## License

MIT. See [LICENSE](LICENSE).

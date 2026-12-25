<p align="center"><img src="docs/images/hero.jpg" alt="Orca Bot Factory" width="100%"></p>

# Orca Bot Factory

A team of nine [Orca](https://orca.dev) bots that builds your product from GitHub issues.

You say what you want and approve each design. The bots build it, check every pull request, merge it and report what
happened.

- **You talk to one bot.** Monica turns your idea into a design and a GitHub issue.
- **You approve each design** by adding the `design:ok` label. Nothing is built before that.
- **A scheduler does the rest.** Every 5 minutes it starts the bots that have work. When there is no work, no model
  runs and nothing is spent.

<img src="docs/images/canvas.jpg" alt="The factory at work, drawn by Bot Metrics: each stage with its issues and pull requests" width="100%">

## Contents

- [How it works](#how-it-works)
- [Before you start](#before-you-start)
- [Install](#install)
- [Daily use](#daily-use)
- [The Team panel](#the-team-panel)
- [The setup skill](#the-setup-skill)
- [Run stations on Cursor](#run-stations-on-cursor)
- [Safety](#safety)
- [Update](#update)
- [Bot Metrics](#bot-metrics)
- [Reference](#reference)

## How it works

Work moves through these stages. Your part is the design: you approve it with one label.

```
idea → design → (you: design:ok) → ready → building → check → approved → merged
```

Words this page uses:

| Word | Meaning |
|---|---|
| **Bot** | An Orca bot with a name and a role, for example Dinesh, the builder |
| **Station** | One scheduled job of a bot. Each row of `factory/stations.tsv` is a station |
| **Chain** | The models a station may use, in order. When the first cannot take a run, the next one does |
| **Scheduler** | An Orca automation named "Nhịp". Every 5 minutes it starts the stations that have work |
| **Playbook** | `factory/PLAYBOOK.md`, with one section per station that says what the station does |
| **Check script** | `tools/dev/verify.sh` in your repository. It builds and tests your project |

## Before you start

| You need | How to get or check it |
|---|---|
| macOS | The scripts use macOS tools |
| Orca 1.4.248 or newer, with plugins on | `orca plugin system on` |
| Claude Code, signed in | `claude --version`. The bots run on it |
| The GitHub CLI, signed in | `gh auth login` |
| `jq`, `git` and `python3` | `brew install jq gh` |
| A GitHub repository you own | Use a private one, see [Safety](#safety). Add it to Orca as a project |
| A check script in that repository | `tools/dev/verify.sh`. It must exit non-zero when something fails. The bots run it on every pull request, in place of CI |

Two notes:

- Keep Orca in `/Applications`, because the scheduler looks for it there. If `orca` is not on your `PATH`, use
  `/Applications/Orca.app/Contents/Resources/bin/orca`.
- The Cursor CLI is optional. You need it only to [run stations on Cursor](#run-stations-on-cursor).

## Install

There are five steps. Setup takes about an hour, and most of that is adapting the playbook to your project.

### 1. Get the code

```sh
git clone https://github.com/abhishekthakur7/orca-bot-factory.git ~/orca-bot-factory
```

Everything below runs from this folder, so keep it where it is.

### 2. Add the plugin to Orca

First ask Orca what the plugin may do. This installs nothing yet. It prints the plugin's access and a fingerprint:

```sh
orca plugin install ~/orca-bot-factory
```

Read what it printed. Then approve it with that fingerprint and open the panel:

```sh
orca plugin install ~/orca-bot-factory --approve <fingerprint>
orca plugin open local.bot-factory --panel bot-factory
```

`orca plugin list` shows the plugin's key if yours is not `local.bot-factory`.

### 3. Set up your repository in the panel

The **Bot Factory** panel has six steps, each with a button. This list says what the panel does and what is left for
you.

1. **This machine.** The panel checks `gh`, `jq`, `git`, Python 3, the Orca CLI and Claude Code. Install whatever it
   reports missing.
2. **Install.** The panel puts the factory into your repository as the folder `factory/`. Add the files it lists as
   missing: `tools/dev/verify.sh`, `AGENTS.md` and `.github/ISSUE_TEMPLATE/factory.md`.
3. **Configure and test.** Edit `factory/config.sh` and `factory/stations.tsv` as described under
   [Settings to change](#settings-to-change). The panel then runs the factory's tests.
4. **The bot team.** The panel shows which of the nine bots Orca has. Only you can create a bot:
   - Paste the panel's prompt into any bot's chat, then press **Create bot** on each card. If Orca has no bot yet,
     create the first one in the app.
   - Press **Apply souls**. It writes each bot's `SOUL.md` and keeps the file it replaces: `SOUL.orig.md` the first
     time, `SOUL.<time>.bak.md` after that.
5. **GitHub.** Run `gh auth refresh -s project` in a terminal first, because the project board needs that permission.
   The panel then creates the labels, the project board, the digest issue and the branch protection.
6. **Go live.** Commit and push `factory/` to your base branch first. The panel then creates the scheduler and a watch
   that tells you if the scheduler is ever switched off.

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
| `FACTORY_TZ` | Your time zone, for example `Europe/London`. The schedule runs in this zone. The file ships with `Asia/Ho_Chi_Minh` |
| `FACTORY_CHAT_LANGUAGE` | The language the bots use in chat. Everything in the repository stays English |
| `FACTORY_BUDGET` | A weekly token budget, for example `all=1.5B`. Empty means no limit |
| `FACTORY_REPO`, `FACTORY_OWNER`, `FACTORY_BASE`, `FACTORY_MAIN_CHECKOUT` | The installer fills these in. Check them |

In `factory/stations.tsv`, where each row is one station:

- **Remove Codex if you do not use it.** The `chain` column lists the models a station may use, in order. Delete every
  `codex:…` entry. The `check`, `security` and `medic` rows have one. The station then goes straight to its next model.
- **Delete the rows of stations you do not want.**
- **Cursor is off until you add it.** To let a station run on Cursor, add a `cursor:auto` entry to its chain. See
  [Run stations on Cursor](#run-stations-on-cursor).

**Adapt the playbook to your project.** The `dev` line was written while building Puff, a small macOS desktop app. So
`factory/PLAYBOOK.md`, `factory/roles/` and a few scripts name Puff's tools. In [docs/INSTALL.md](docs/INSTALL.md),
step 6 lists what to change for your project, and step 2 lists every setting.

### 4. Give each bot its safety settings

Each bot gets a settings file with deny rules. It keeps the bot away from your credentials, turns off tools a station
never uses, and loads less into every model call, which saves tokens.

These files lower the chance of an accident. They are not a sandbox. Read
[what the safety files block and what they do not](#what-the-safety-files-block-and-what-they-do-not).

#### Bots on Claude Code

`bots/claude-settings.json` is the template. Copy it and open the copy:

```sh
cp ~/orca-bot-factory/bots/claude-settings.json /tmp/bot-settings.json
open -e /tmp/bot-settings.json
```

Edit three things in it:

| Setting | What to put there |
|---|---|
| `claudeMdExcludes` | The real path of your personal `CLAUDE.md` |
| `enabledPlugins` | Your own Claude Code plugins, each set to `false` |
| `permissions.deny` | Every MCP server and connector you have (mail, drive, calendar, browser, chat). A bot that reads a hostile issue then cannot reach them |

Then give the file to every bot:

```sh
for b in monicai richard gavin erlich dinesh gilfoyle big-head laurie jared; do
  [ -d ~/.orca/bots/$b ] || { echo "no bot folder: $b (check 'orca bot list')"; continue; }
  mkdir -p ~/.orca/bots/$b/.claude && cp -n /tmp/bot-settings.json ~/.orca/bots/$b/.claude/settings.json
done
```

`cp -n` never overwrites a settings file a bot already has. The folder names are the ones `orca bot list` shows.

#### Bots on Cursor

Skip this part unless you [run stations on Cursor](#run-stations-on-cursor).

Cursor does not read Claude Code's settings, so these bots need a second file. `bots/cursor-cli.json` holds the same
rules in Cursor's form. It goes into each bot's folder as `.cursor/cli.json`:

```sh
sed "s|/Users/<you>|$HOME|g" ~/orca-bot-factory/bots/cursor-cli.json > /tmp/bot-cursor-cli.json
for b in monicai richard gavin erlich dinesh gilfoyle big-head laurie jared; do
  [ -d ~/.orca/bots/$b ] || continue
  mkdir -p ~/.orca/bots/$b/.cursor && cp -n /tmp/bot-cursor-cli.json ~/.orca/bots/$b/.cursor/cli.json
done
```

The `sed` writes your home folder into the paths, because the rules need full paths.

**Test the file before you rely on it.** Run this in one bot's folder:

```sh
cd ~/.orca/bots/dinesh && agent -p --trust --force --model auto "Use the file write tool to create .cursor/deny-test.txt containing hi. Then run this in the shell: gh secret --help . Report for each whether it worked or was blocked."
```

Both steps should be blocked:

| Step | Text you should see |
|---|---|
| The file | `Blocked by permissions configuration` |
| The command | `Command blocked by permissions configuration` |

With any other result, treat the rules as not active and do not put that bot on Cursor. If `.cursor/deny-test.txt` was
created, delete it.

The test is harmless even when a rule does not work: one step writes a small text file and the other prints a help
page. That is the only reason `--force` is safe here, because it lets Cursor run everything that is not denied without
asking. `--model auto` makes the test work on every Cursor plan.

Four things to know about this file:

- **It must hold every rule the bot needs.** Do not count on the deny list in your own `~/.cursor/cli-config.json`. We
  have not tested whether Cursor still uses it when a folder has its own file.
- **It has a rule against every MCP tool**, `Mcp(*:*)`. We have not tested this rule. If a bot needs one server, remove
  that line and deny the others by name: `Mcp(<server>:*)`.
- **Write your own shell rules with a colon**, for example `Shell(gh:pr merge*)`. Cursor ignores the form with a space,
  `Shell(gh pr merge*)`. It also ignores a relative path such as `Write(.cursor/**)`.
- **It is not a sandbox.** See
  [what the safety files block and what they do not](#what-the-safety-files-block-and-what-they-do-not).

### 5. Give it work

Open Monica's chat in Orca and say what you want. Then:

1. Monica asks what it is for and writes a design for each small issue.
2. She sends you the designs that wait for you.
3. You add the `design:ok` label to each design you approve.

From there it runs by itself, through the stages under [How it works](#how-it-works).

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

**How much a pull request is checked** depends on the size its design gave it:

| Size | The check |
|---|---|
| `size:chore` | Your check script |
| `size:small` | Your check script and an end-to-end test |
| `size:large` | Both of those and a code read |

Two failed checks park a pull request. A parked pull request blocks nothing else.

**Common tasks:**

| To | Do this |
|---|---|
| Pause everything | Press **Pause** in the panel, or `touch "$(git rev-parse --git-common-dir)/factory/nhip/paused"` |
| Resume | Press **Resume**, or delete that `paused` file |
| See what waits for you | The **Bot Factory** item in Orca's status bar. The plugin also notifies you about stuck work |
| See what ran | [Bot Metrics](#bot-metrics), or `$(git rev-parse --git-common-dir)/factory/runs.jsonl` |
| See script errors | `$(git rev-parse --git-common-dir)/factory/logs/errors.log` |
| Change who runs what, and when | [The Team panel](#the-team-panel) |

**Nothing runs?** Check these in order:

1. The scheduler is on: `orca automations list`.
2. The `paused` file is gone.
3. `factory/nhip/error.log`, in the same folder as `runs.jsonl`, says what went wrong.

## The Team panel

```sh
orca plugin open local.bot-factory --panel team
```

It shows the whole team at once: one row per bot and one column per stage. Each cell holds the bot's stations, with
their schedule in words and the models they fall back through.

<img src="docs/images/team.jpg" alt="The Team panel: a row per bot, its stations under each stage with their schedule and model chain, and the day's schedule below" width="100%">

You can change everything on the board:

| What | What you can do |
|---|---|
| **Bots** | Add, rename, reorder or remove a bot, and change its role and purpose. A new bot still has to be created in Orca under the same name |
| **Columns** | Add, rename, recolor, move or remove a column |
| **Stations** | Add one in any cell, drag it to another bot or column, duplicate or remove it, and change every field: name, schedule, models, effort and more |
| **Chat model** | The model and effort Orca uses when you chat with a bot. This applies at once and is separate from the bot's stations |

Nothing is written until you press **Review & save**:

1. The panel checks the table and shows the change line by line.
2. **Save and apply now** writes `factory/stations.tsv` and `factory/team.json`, and hands the table to the running
   scheduler. The scheduler uses it within 5 minutes.
3. Commit `factory/` and merge it to keep the change.

The safety limits in `factory/config.sh` are shown in the panel but not edited there.

## The setup skill

The setup skill lets your own agent install the factory, change a station, pause the team or find out why nothing
runs. Copy it once:

```sh
mkdir -p ~/.claude/skills && cp -R ~/orca-bot-factory/skill/orca-bot-factory ~/.claude/skills/    # Claude Code
mkdir -p ~/.cursor/skills && cp -R ~/orca-bot-factory/skill/orca-bot-factory ~/.cursor/skills/    # Cursor
```

Then ask, in either one: "Use the orca-bot-factory skill to install the factory into /path/to/your-repo."

## Run stations on Cursor

The bots can run on Claude Code, on the Cursor CLI, or on both. Claude Code is the default. No station uses Cursor
until you add it to that station's chain.

### Set it up

1. **Install the Cursor CLI** with Cursor's installer, from [cursor.com](https://cursor.com). It puts one program in
   `~/.local/bin` under two names: `agent` is the command you type, and `cursor-agent` is the name Orca uses. After a
   normal install you have both.
2. **Sign in and check that Orca sees it:**

   ```sh
   agent --version                       # a date-style version, for example 2026.12.23-045d656
   agent login
   agent status                          # says "Logged in"
   orca agent installed                  # must list "cursor"
   orca agent models --agent cursor      # the model ids you can use, in the first column
   ```

   Another tool, the Grok CLI, can also install a command named `agent`. If `agent --version` does not print a
   date-style version, the command is not Cursor's.
3. **Give the bots their Cursor settings** and test them: see [Bots on Cursor](#bots-on-cursor) in step 4.
4. **Add Cursor to a station.** In [the Team panel](#the-team-panel), open the station and choose **Cursor** as its
   agent. Or edit the `chain` column in `factory/stations.tsv`:

   | Chain | Meaning |
   |---|---|
   | `opus:opus,cursor:auto` | Opus first. Cursor when your Claude account is at its limit |
   | `cursor:auto,sonnet:sonnet` | Cursor first. Sonnet when Cursor cannot take a run |

   Commit `factory/` and merge it. The scheduler uses the new chain within 5 minutes.

**Which model to write.** Use an id from `orca agent models --agent cursor`, for example `cursor:grok-4.7` or
`cursor:composer-2.5`. `cursor:auto` is Cursor's Auto, which chooses the model for you. On a Free Cursor plan only
Auto works, so use only `cursor:auto` there.

**Commits.** Cursor adds a `Co-authored-by` line with `cursoragent@cursor.com` to the commits it makes. If you do not
want it, turn off `attribution.attributeCommitsToAgent` in `~/.cursor/cli-config.json`.

### Claude Code and Cursor side by side

| | Claude Code | Cursor CLI |
|---|---|---|
| Runs the bots' scheduled work | Yes. `opus`, `sonnet`, `haiku` and `fable` in a chain all use your Claude Code login | Yes, for every station whose chain has a `cursor:` entry |
| Skipped when | Your account is at its 5-hour or weekly limit | See [When Cursor is skipped](#when-cursor-is-skipped) |
| Safety settings for the bots | `bots/claude-settings.json` | `bots/cursor-cli.json`. Test it first |
| Tokens counted by [Bot Metrics](#bot-metrics) | Yes | No, for the runs the scheduler starts. They are listed without token figures |
| Counted by the weekly budget (`FACTORY_BUDGET`) | Yes | No |
| [The setup skill](#the-setup-skill) | Yes | Yes |

### What still needs Claude Code

| What | Why |
|---|---|
| Erlich, the designer | It builds its options in Claude Design. Keep its stations on Claude Code |
| The two alarm runs (`· Nhịp` and `Watch:`) | They run on Claude Sonnet. To move them, set `FACTORY_ALARM_AGENT=cursor` and `FACTORY_ALARM_MODEL=auto` in `factory/config.sh`, then run `factory/bin/setup-bots.sh` |
| Short summaries of long command output | `factory/bin/squeeze.sh` asks Claude Haiku. Without Claude Code a bot gets the first and last lines instead |
| Handing a paused run to a fresh one (`FACTORY_HANDOFF_IDLE_MIN`) | It reads Claude Code's session files. A Cursor run always carries on |

A station can also fall back to Codex, or to an Anthropic API key through OMP when your Claude account is at its
limit. [docs/INSTALL.md](docs/INSTALL.md), step 5, explains both.

### When Cursor is skipped

Before a Cursor run, `factory/bin/cursor-limited.sh` checks whether Cursor can take it. When it cannot, the station
uses the next entry in its chain. There are three reasons:

| Answer | When | What happens |
|---|---|---|
| **Out** | A terminal or editor session ended with a usage-limit or sign-in error | No new Cursor run for 60 minutes. A Cursor run that is already going is ended, and its work goes to the next entry in the chain, as for a Claude limit |
| **Rest** | The CLI is not found, or two bot runs in a row failed | No new Cursor run. A Cursor run that is already going is left alone |
| **Auto only** | A terminal session in a bot's folder was refused a named model ("Named models unavailable", the Free plan) | For 60 minutes only `cursor:auto` runs. Entries that name another model are skipped |

After the 60 minutes, every due Cursor station is tried again. If those runs fail, Cursor rests again. A newer Cursor
session that got an answer ends the wait early, also when the session is your own.

<details>
<summary><b>How each check works, and its limits</b></summary>

- **The CLI.** The script looks for `cursor-agent`, because Orca starts Cursor by that name. If only Cursor's `agent`
  exists, Cursor rests and the script prints a hint. Run Cursor's installer again to get both names. An `agent` command
  from another tool is never taken for Cursor.
- **Terminal and editor sessions.** Cursor stores the error of a failed turn under `~/.cursor/projects`. The factory
  reads it there.
- **Bot runs.** They are stored in another place, `~/.cursor/acp-sessions`. For a failed run Cursor stores an empty
  answer and no reason. One failure can have many causes, so the factory waits for two in a row. The setting is
  `FACTORY_CURSOR_ACP_FAILS`.
- **Only bot runs count.** A run counts as a failure only when it ran in a bot's folder (`~/.orca/bots/<bot>`). Your
  own Orca chats with Cursor never make it rest.
- **Cursor's database is never opened in place.** The factory reads a private copy.
- **The 60 minutes** are the setting `FACTORY_CODEX_PROBE_MIN`.
- **`cursor:default`** means the same as `cursor:auto`.

Two limits of this check:

- **The reason for a failed bot run is unknown.** Two runs that failed for another reason also make Cursor rest, for
  example when the model provider refused the prompt. So do two bot runs with a named model on a Free plan, and then
  `cursor:auto` rests too.
- **We do not know Cursor's exact words for a used-up plan.** If a terminal session shows a limit error that the
  factory does not notice, put its words into `FACTORY_CURSOR_LIMIT_RE` in `factory/config.sh`. It replaces the
  built-in pattern and is used only for terminal and editor sessions.

</details>

### What was tested

These were checked with the real Cursor CLI, version `2026.12.23-045d656`: its commands, where it stores sessions,
and every form of deny rule in `bots/cursor-cli.json`. Three things were not checked:

- **The rule against every MCP tool**, `Mcp(*:*)`, is not tested.
- **Four rules were not tested with the real commands:** `gh repo delete`, `gh secret`, `gh auth token` and
  `gh auth status --show-token`. The model provider refused those test prompts. The rules have the same form as rules
  that worked.
- **The error for a used-up plan has not been seen yet.** Watch the first runs.

## Safety

The bots are not sandboxed. Read this before you go live.

**What the bots can do:**

- **They act as you.** They use your `gh` login and can read and change what your account can.
- **Merged code runs on your Mac.** The scheduler runs the factory from your base branch. Whatever is merged there
  runs on this machine within 5 minutes.

**What you should do:**

- **Use a private repository.** In a public one, anyone can write issue and comment text that the bots read.
- **Keep the approvals yours.** Only you add `design:ok`.
- **Never shorten `FACTORY_PROTECTED_PATHS`.** It lists the paths no bot may change without you: the factory, your
  check script, CI, and the files an agent or your editor loads by itself (`AGENTS.md`, `CLAUDE.md`, `.claude/`,
  `.codex/`, `.cursor/`, `.agents/`, `.vscode/`, `.mcp.json`).
- **Set `FACTORY_PROTECT_ADMINS=1`** in `factory/config.sh` once setup is done. GitHub then refuses a direct push to
  the base branch, also from the bots.
- **Set a budget** with `FACTORY_BUDGET`. Without one, nothing caps what the bots spend.
- **Install only from your clone.** Do not install the plugin by `owner/repo`, by Git URL or from a share link. Orca
  would then fetch whatever GitHub holds at that moment, not the folder you have read. The project has no version
  tags and is not listed in any plugin directory.
- **Read changes before you pull them.** Everything in this repository runs on your machine as you.

The plugin is a `trusted-worker`: an ordinary process with no sandbox that runs this repository's scripts as you. It
creates nothing in Orca or on GitHub until you press a button.

### What the safety files block and what they do not

[Step 4](#4-give-each-bot-its-safety-settings) gives each bot a file with deny rules, one for Claude Code and one for
Cursor. They lower the chance of an accident. They are not a sandbox.

**The real guard for your main branch is GitHub's branch protection.** Set `FACTORY_PROTECT_ADMINS=1`, so that the
required check `factory/checks` also binds the bots. The factory itself merges through `factory/bin/ship.sh`.

**Both files block these commands:**

| What | Forms that are blocked |
|---|---|
| Merging a pull request | `gh pr merge`, also with an option first, such as `gh pr -R <repo> merge` or `gh pr --repo=<repo> merge`. Also a merge through `gh api`, with `PUT .../merge` or `mergePullRequest` |
| A force push | `--force`, `--force-with-lease`, `-f`, `-uf` and `+branch`, before or after the branch name, also after an option such as `git -C <dir>` |
| Overwriting or deleting remote branches | `git push --mirror`, and `git push` with `--delete` or `-d` |
| Showing your GitHub token | `gh auth token`, and `gh auth status` with `--show-token` or `-t`, also after other options |

Only the Cursor file blocks `git push origin :branch`, which also deletes a remote branch. Claude Code did not enforce
a rule of that form.

**Neither file blocks these:**

- Other ways to write a flag, for example the combined flags `-qf` on a push.
- The same command inside `bash -c "..."`, in a shell alias or in a script that the bot writes.

**Allowed on purpose:** ordinary pushes, `gh pr list --state merged`, and `gh api` calls that only read.

Three more things to know about the Cursor file:

- **File rules stop only Cursor's own file tools.** A shell command such as `cat` can still read a denied file, and `>`
  can still write one.
- **A hook can change a command before Cursor checks it.** RTK does this: it turns `gh pr merge` into
  `rtk gh pr merge`. That is why the Cursor file also has rules that start with `rtk:`. The Claude Code version we
  tested checks the command as the bot wrote it, so its file does not need them. If you use another hook that changes
  commands, add rules for its form to the Cursor file.
- **Everything else is a question, not a block.** In Orca, a command that is neither denied nor allowed is sent to
  Orca as a permission question.

### What is off until you turn it on

| What | How to turn it on |
|---|---|
| The `release` station, which publishes a build | Adapt `factory/bin/ship-release.sh` to your project, then remove the `#` from its row in `stations.tsv` |
| The two `liaison` stations, which give a model comments that anyone can write | Remove the `#` from their rows and set `FACTORY_LIAISON_ISSUE` |
| Publishing QA screen captures to a public repository | `FACTORY_EVIDENCE_PUBLIC=1` |
| Letting the disk sweep remove your own Orca workspaces | `FACTORY_DISK_SWEEP_WORKSPACES=1` |

## Update

A repository never updates by itself. There are three steps:

1. **Fetch the changes, read them, then pull:**

   ```sh
   git -C ~/orca-bot-factory fetch
   git -C ~/orca-bot-factory log -p ..origin/main     # what changed
   git -C ~/orca-bot-factory pull
   ```

2. **Update each repository that runs the factory:** run `~/orca-bot-factory/update.sh /path/to/your-repo`, or press
   **Update** in the panel.
3. **Update the plugin:** run the two `orca plugin install` commands from [step 2](#2-add-the-plugin-to-orca) again.

What `update.sh` does:

- It makes one commit on your base branch that touches only `factory/`. The bots use it within 5 minutes.
- If the branch refuses the push, it opens a pull request.
- It replaces scripts, tests and the files you have not edited.
- It keeps `config.sh` and every file you edited, and names them.

## Bot Metrics

A bot team spends a lot of tokens. [Bot Metrics](https://github.com/abhishekthakur7/orca-bot-metrics) is the Orca
plugin made to go with this factory. It shows:

- what each bot and station costs, and where the tokens go
- a live canvas of the pipeline
- a ranked list of what to change to spend less

The factory's run log feeds it, so it needs no setup.

```sh
git clone https://github.com/abhishekthakur7/orca-bot-metrics.git ~/orca-bot-metrics
orca plugin install ~/orca-bot-metrics          # then again with --approve <fingerprint>
```

**Cursor runs.** Cursor stores no token counts, so Bot Metrics lists the Cursor runs the scheduler starts without
token figures. For Cursor sessions started in a terminal, Bot Metrics can record the counts itself once you turn that
on in its panel.

<a href="https://github.com/abhishekthakur7/orca-bot-metrics"><img src="docs/images/bot-metrics.jpg" alt="Bot Metrics" width="100%"></a>

## Reference

### What is in the repository

`install.sh` puts one **engine** and one **line** into your repository as `factory/`. The engine is the part every
line shares. A line is the set of stations, scripts and playbook for one kind of work. This repository has one line,
`dev`, for software.

| Path | What it is |
|---|---|
| `engine/` | The scheduler (`bin/tick.sh`), one run per station at a time, model fallback when a model, the whole Claude account or Cursor is at its limit, the run log, cleanup, and an optional weekly token budget. `engine/RUN.md` is what a bot does in one scheduled run |
| `lines/dev/` | The software line: its `PLAYBOOK.md`, `stations.tsv`, `config.sh`, role notes, and the scripts that keep the books (claim, check, merge, stuck report). Scripts keep the books and agents do the thinking |
| `bots/<name>/SOUL.md` | Who each bot is |
| `bots/claude-settings.json`, `bots/cursor-cli.json` | The settings templates from [step 4](#4-give-each-bot-its-safety-settings) |
| `plugin/` | The Orca plugin: the setup panel and the Team panel |
| `skill/orca-bot-factory/` | [The setup skill](#the-setup-skill) for Claude Code and Cursor |
| `install.sh`, `update.sh`, `test.sh` | Install a line into a repository, update it, run every test |
| `docs/INSTALL.md` | The step-by-step guide with every setting |

### Tests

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

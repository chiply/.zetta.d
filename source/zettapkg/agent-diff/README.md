# agent-diff

Watch what coding agents are doing to a repository, as it happens.

`, g a` (or `M-x agent-diff`) opens a diff of the current project that
keeps itself up to date. It shows every change since the last commit,
including files git does not know about yet, and refreshes within a
fraction of a second of a file changing. It does not move your cursor or
scroll unless the text you are looking at changes. It knows which agent
made each change, and can also show only what an agent did since your
last prompt or since its session began.

```
 [HEAD +214 −9]  turn +41 −3  session +198 −9 · 4 files · 1 folded (612 lines, S-TAB) · parser-fix · changed 2s ago
  20:51:13  Bash   src/lexer.el       parser-fix
  20:51:08  Write  test/lexer-test.el parser-fix
  20:50:40  Edit   src/parser.el      parser-fix

▼ src/parser.el  +12 −3  parser-fix
▼ @@ -40,7 +40,9 @@ (defun parser--read-token
...
▶ @@ -88,6 +90,7 @@ (defun parser-parse  3 changed lines folded (+2 −1) · TAB

▶ yarn.lock  +600 −12   612 lines folded (a generated file) · TAB
```

agent-diff is part of zetta: the package is in this directory and the
zetta module that loads it is `modules/tools/agent-diff.el`. It works
with any agent that edits files, but it identifies agents through Claude
Code's hooks (see [Setup](#setup)).

## The buffer

**The header line** reads, from left to right:

- the lines added and removed against each of the four baselines. The
  one shown is in brackets. A `—` means that baseline has no snapshot
  (see [Baselines](#baselines));
- how many files changed;
- how many of them are folded, and how many changed lines that hides
  (see [Folded files](#folded-files));
- the active agent, with `(picked)` if you chose it and `only its N` if
  you are showing only its files;
- `N/M reviewed`, once you mark hunks reviewed;
- `following`, while follow is on;
- how long ago the files last changed, `…` while a refresh runs, and any error.

`agent-diff-header-format` replaces it with one of your own, drawn from
`agent-diff-header-baselines` and `agent-diff-header-notes`. zetta's
(`modules/tools/agent-diff.el`) has a row for each baseline, so it fits a
sidebar: its label, counts and number of files. The baseline shown is a
filled chip, and clicking a row shows that baseline. A last row has the
active agent and the other notes, without the time of the last change.

**The first three lines** list the latest edits, newest first: the
time, the tool, the file and the agent. An edit made with the Edit or
Write tool shows that tool. An edit made by a shell command shows `Bash`
once the command has finished. A change that no agent claims, such as
one of yours or a command still running, shows `change`.

**Each file is a section.** Its heading is a band across the window:
`▼` (or `▶` when folded), the path, its own `+added −removed`, notes
such as `new file`, `deleted`, `renamed from …`, `staged` or `partly
staged`, what `agent-diff-file-notes-functions` say about it (in bold;
zetta's module puts the file's error and warning counts there), and
the agents that edited it since the baseline. git's
`index`, `---` and `+++` lines are left out: the heading says what they
did, and staging builds its patches from the diff itself. A blank line
separates files.

**Each hunk** starts with its `@@` line, marked `▼`, or `▶` with a count
when folded. Its lines are coloured by `diff-mode`.

## Keys

The keys work in Evil's normal state too, except the digits: there they
are `z1`, `z2` and `z3`.

| key            | does                                                           |
|----------------|----------------------------------------------------------------|
| `n` / `p`      | next / previous hunk                                           |
| `N` / `P`      | next file / this file's heading, then the previous one         |
| `RET`          | visit the source line in another window                        |
| `TAB` (`za`)   | fold or unfold the hunk at point; on a heading, the file       |
| `S-TAB`        | cycle the levels: files → hunks → everything                   |
| `1` `2` `3` (`z1` `z2` `z3`) | show that level; `zM` = 1, `zR` = 3              |
| `b`            | next baseline: HEAD → turn → session → main → HEAD             |
| `F`            | fetch the main branch and diff again (after a merge upstream)  |
| `a`            | pick the active agent, or go back to following the last editor |
| `A`            | show only the active agent's files, or everything again        |
| `s` / `S`      | stage the hunk / the whole file                                |
| `u` / `U`      | unstage the hunk / the whole file                              |
| `x`            | revert the hunk in the working tree (asks first)               |
| `c`            | commit what is staged (opens Magit's commit buffer)            |
| `r` / `R`      | mark the hunk / the whole file reviewed, or not                |
| `f`            | follow: after each refresh, go to the newest change            |
| `t`            | syntax highlighting on or off in this buffer                   |
| `o`            | the active agent's next repository, when it changed several    |
| `gr` (or `g`)  | refresh now                                                    |
| `q`            | bury the buffer                                                |

## Baselines

The diff can start from four points, and `b` cycles through them:

- **HEAD**, the default: everything not yet committed. This is the same
  as `git diff HEAD` plus untracked files.
- **turn**: what changed since you last sent the active agent a prompt.
  It shows what the agent is doing now, not what earlier turns or other
  people did before that.
- **session**: what changed since the active agent's session started.
- **main**: what changed since this branch left the main one, commits
  included, as a pull request would show it. What the main branch gained
  since then is left out. On the main branch itself, it is what you have
  not pushed yet. The branch is the one the remote calls its default
  (`origin/main`, say), as of your last fetch; set
  `agent-diff-main-branch` for another, per repository if you like.

  agent-diff never fetches by itself. Once a merge request is merged,
  `F` fetches the main branch, and nothing else, then diffs again; a
  merged branch then shows only what is not committed. A squash merge
  is the exception: the branch's own commits never enter main, so they
  stay in the diff until you move to main or rebase onto it.

The turn and session baselines come from snapshots the hook takes when a
session starts and when you send a prompt (see [Setup](#setup)). A
snapshot copies the working tree into git's object store, including
untracked files, and leaves your index alone.

An agent with no snapshot for a baseline (for example one that started
before the hook was installed) shows `—` there. Choosing that baseline
shows HEAD instead. Git deletes unreferenced snapshots after about two
weeks; if one is gone, the header says so.

## Agents

The **active agent** is the one that edited the repository last. The
turn and session baselines are its baselines. Press `a` to pick another
agent, or to go back to following whoever edits last. `A` narrows the
buffer to the files the active agent edited since the baseline.

Agents are named after their tmux pane: the name the agent that opened
the pane gave it, or else the pane's agent session name. Outside tmux,
an agent shows as `claude` and the first characters of its session id.

**What counts as an agent's edit:**

- every file it changes with Edit, Write, MultiEdit or NotebookEdit;
- every file a shell command changes. The hook snapshots the repository
  before each command and compares it afterwards.

**Edits that are credited to the wrong agent, or to none:**

- a change someone else makes while an agent's command is running is
  credited to that agent;
- a command an agent leaves running in the background is compared as
  soon as it starts, so later changes are not credited to anyone;
- a command is compared in the repository it started in and in every
  other repository the session has already changed. A command that
  changes a repository the session has not touched yet is not credited.

None of this affects the diff itself, which always shows every change.
It affects only the labels, the turn and session totals, and `A`.

### An agent in more than one repository

A diff buffer shows one repository. An agent that changes several, say
a pipelines repository and an infrastructure one, has a diff buffer for
each, and each has that agent's own turn and session baselines:

- The repository the session began in is snapshotted at each prompt, as
  above. Any other is snapshotted just before the agent's first change
  there in a turn, and that snapshot is dated when the turn began.
- Its repositories always come in the same order: the one its session
  began in first, then the others in the order it began working in them.
  Which it changed last does not matter.
- The diff's header line gets a row naming them, with each one's turn
  counts. This buffer's is highlighted. Click another, or press `o`, to
  show it in the same window with the same agent and baseline.

## Staging, committing and reverting

On a hunk, `s` stages it and `u` unstages it; `S` and `U` do the whole
file at point, renames included. A file's heading says `staged` or
`partly staged`.

`x` reverts the hunk at point in the working tree after asking. On a
new file's only hunk this deletes the file, and the question says so.
Against the turn or session baseline, `x` undoes just the agent's
change.

`c` commits what is staged through Magit's commit buffer. Without Magit
it asks for a message. It refuses when nothing is staged.

Staging works against the turn and session baselines too, as long as
the hunk's lines still match the index. When they do not, or the file
has changed since the diff was drawn, git's message is shown and nothing
is applied.

Hunk actions need the hunk's `@@` line on screen: on a folded file,
unfold it first (`TAB`). `S` and `U` work either way.

## Folding

`TAB` folds the hunk at point to its `@@` line, or, on a file's heading,
the whole file to its heading. `TAB` again unfolds it.

The whole buffer folds by level, as in Magit:

1. **files**: one heading per file, with its counts. An overview.
2. **hunks**: the files and each hunk's `@@` line.
3. **everything**, big and generated files included.

`S-TAB` steps through them, and `1`, `2`, `3` jump to one (`z1`, `z2`,
`z3` in Evil's normal state, where digits are counts; `zM` and `zR`
also work). Point stays with the file it was in. Hunks that arrive after
you choose level 2 come in unfolded, so new changes show.

Some files start folded: those with more than 400 changed lines
(`agent-diff-collapse-lines`), and those whose names look generated:
lock files, `go.sum`, minified JavaScript and CSS, source maps
(`agent-diff-collapse-regexps`). A folded file's heading ends with a
block in reversed colours that says how many changed lines it hides,
and why it started folded.

Folded files still count in every total. The header line says how many
files are folded and how many changed lines that hides, so a total much
larger than the buffer is never a mystery.

Folding is remembered while agents keep working. A folded or unfolded
file stays that way however it changes. A folded hunk stays folded
until its own lines change: then it opens again, so you see what is
new. The hunk keys work on folded hunks too: `s`, `u` and `x` act on the
hunk whose `@@` line point is on.

## Syntax highlighting

The code in each hunk is coloured in its own language, on top of the
added and removed backgrounds. `t` turns it off or on in one buffer;
`agent-diff-syntax` sets the default. Added and unchanged lines are
coloured from the whole file. Removed lines are no longer in it, so
they are coloured from the hunk alone, which can go wrong in a hunk
that starts inside a long string or comment. Only hunks on screen are
coloured, and a hunk is coloured again when it changes.

## Colours of added and removed lines

A theme's diff faces are strong enough to be the only colour on a line,
which drowns syntax colours. So the added and removed backgrounds here
keep the theme's hues but are faint, equally so in any theme, light or
dark, and the code keeps its usual ink. Words changed within a line are
a step stronger. `agent-diff-tint` sets the strength (2.0 is twice as
strong); nil leaves the theme's faces alone. They follow a change of
theme. Only diff buffers are affected, not Magit or other diffs.

## Reviewing as it changes

- **New lines flash.** The `+` and `-` lines that are new since the
  last refresh are highlighted, and the highlight fades over four
  seconds (`agent-diff-fade-seconds`). Only those lines: a one-line edit
  to a new file, which is a single hunk, lights that line, not the file.
  Switching baseline or agent does not flash, because that changes the
  whole diff.
- **Follow** (`f`). Off by default, so nothing moves unless you move it.
  When it is on, each refresh puts the cursor on the newest change and
  scrolls only if that change is off screen.
- **Reviewed marks** (`r`, `R`). `r` dims the hunk at point, tags it
  `reviewed` and moves to the next hunk, so pressing `r` repeatedly
  works through the diff. A mark clears itself as soon as that hunk
  changes again; changes elsewhere leave it alone. The header counts
  them. The marks are kept per repository in `reviewed.eld` in
  `agent-diff-log-directory`, so they outlast the buffer and Emacs, and
  every diff of the repository shares them. A commit drops the marks of
  the hunks it took.

## The sidebar and the tab bar

`agent-diff-track-mode` starts a few seconds after Emacs does. It
follows every repository's edit log, whether or not a diff buffer is
open. For each agent active in the last two days
(`agent-diff-track-days`), it counts the lines changed this turn and
this session, in the files that agent edited.

- **The tmuxel sidebar** (`, T b`) adds those counts to each agent's
  row: `+41 −3 Σ +198 −9` means this turn, then the session (Σ). For an
  agent that changed several repositories they are summed, `in 2 repos`
  follows, and the tooltip has each. Press `=` on an agent row to open
  that agent's diff on the turn baseline with the agent picked, one
  buffer for each of its repositories. On an agent that has not edited
  yet, `=` opens the diff of its pane's repository.
- **Terminal and diff together**: `C-RET` on a row opens its terminal,
  as `RET` does, and its diff in a sidebar on the right. Several
  repositories are stacked there, the one its session began in on top.
  On another agent, both are swapped in place. A diff starts two text sizes down;
  after that it keeps the size you give it, until its buffer is killed.
  Rows have two bars at the left: the first marks the terminal on
  screen, the second the diff on screen. Both on one row: they belong
  together.
- **The tab bar** (row 2, right) sums every agent's changes this turn,
  with `·N` when more than one agent has changes. It is hidden until an
  agent has changed something this turn. Hover for each agent and its
  repository, click to open the latest agent's diff, and use the menu to
  open any of them.
- **Unreviewed lines.** The tracker also counts, against HEAD, the lines
  agents changed in the files they edited that are not marked reviewed.
  `agent-diff-unreviewed` returns them per repository, and
  `agent-diff-unreviewed-staged` counts the staged ones, for a check
  before a commit. In zetta the tab bar shows `N unreviewed`, and Magit
  asks before committing staged agent hunks that nobody marked.

## Setup

On a machine set up from `~/.files`, it is already done:

- `fswatch` is in the Brewfile. Without it the buffer still works,
  refreshing on agent edits and on `gr`, and the header says
  `not watching files (fswatch?)`.
- `~/.claude/agent-diff-hook.sh` is a symlink into `~/.files`, and
  `install_claude_hooks.sh` adds it to `~/.claude/settings.json`. The
  installer is safe to run again; it replaces its own entries and
  leaves your other hooks alone. It adds the hook to:
  - **SessionStart** and **UserPromptSubmit**: snapshots for the
    session and turn baselines. These run before the agent continues,
    taking 20–300 ms depending on the repository.
  - **PreToolUse**, for Bash: the snapshots taken before a command, one
    per repository the session has changed, about 50 ms each on a
    repository the size of `.zetta.d`. For Edit, Write, MultiEdit and
    NotebookEdit: the snapshot of a repository the agent has not yet
    changed this turn. Otherwise it checks and returns.
  - **PostToolUse**, for Edit, Write, MultiEdit, NotebookEdit and Bash:
    logs the edit. It runs in the background, so the agent does not wait
    for it.

Prompts that are a background task reporting back do not start a new
turn.

## How it works

Each refresh copies the real index to a temporary file, adds the whole
working tree to that copy (`git add -A`) and writes it as a tree. It
then diffs the baseline against that tree. Your index is never touched,
and the copy keeps git's file-stat cache, so only changed files are
read again. On `.zetta.d` this takes 20–90 ms. The buffer text is then
updated with `replace-buffer-contents`, which changes only the
characters that differ, so point, marks and window positions stay put.

Each repository has one log, in `~/.local/state/agent-diff/`, named
after the repository's path with `/` written as `!`. Each line is a
JSON object:

```
{"event":"edit","session":"…","at":1797290765,"pane":"%48","agent":"parser-fix","path":"src/lexer.el","tool":"Bash"}
{"event":"turn","session":"…","at":1797290700,"pane":"%48","agent":"parser-fix","tree":"96003ca…"}
```

When a log passes 5000 lines it is cut to the last 2000. Session and
turn lines from the last 30 days are always kept, because the baselines
depend on them. Appending and trimming share a lock, so no line is lost.

Two processes watch for changes:

- one `fswatch` per diff buffer, on the working tree. It skips the
  git-ignored directories (`agent-diff-watch-excludes-max`), but not
  `.git/HEAD`, the index or refs, so commits, staging and checkouts
  count;
- one `fswatch` on the log directory. Emacs' own file watching on macOS
  misses lines appended to a file that already exists, so it is used
  only when fswatch is missing.

Changes within 150 ms of each other refresh once (`agent-diff-delay`).
A diff buffer that is not on screen only notes that it is out of date,
and refreshes when it is shown again.

## Options

| option                          | default                    | what                                                     |
|---------------------------------|----------------------------|----------------------------------------------------------|
| `agent-diff-collapse-lines`     | 400                        | fold a file with more changed lines than this            |
| `agent-diff-collapse-regexps`   | lock files, `go.sum`, …    | fold files whose names match                             |
| `agent-diff-fade-seconds`       | 4.0                        | how long new hunks stay highlighted; nil turns it off    |
| `agent-diff-syntax`             | t                          | highlight the code in hunks in its own language          |
| `agent-diff-syntax-max`         | 50000                      | leave hunks with more characters than this plain         |
| `agent-diff-tint`               | 1.0                        | strength of the added and removed backgrounds; nil for the theme's |
| `agent-diff-main-branch`        | nil                        | the branch `main` compares with; nil finds it            |
| `agent-diff-header-format`      | the built-in line          | the buffer's `header-line-format`                        |
| `agent-diff-delay`              | 0.15                       | wait this long after a change before refreshing          |
| `agent-diff-track-days`         | 2                          | agents idle for longer are not counted                   |
| `agent-diff-log-directory`      | `~/.local/state/agent-diff` | where the hook writes the logs                           |
| `agent-diff-fswatch-program`    | `"fswatch"`                | nil not to watch the working tree                        |
| `agent-diff-git-program`        | `"git"`                    | the git executable                                       |
| `agent-diff-watch-excludes-max` | 200                        | most ignored paths passed to fswatch to skip             |

Faces: `agent-diff-file-heading` (the band), `agent-diff-tag`,
`agent-diff-added`, `agent-diff-removed`, `agent-diff-agent`,
`agent-diff-recent`, `agent-diff-staged`, `agent-diff-fresh` (the
flash), `agent-diff-reviewed`, `agent-diff-folded` and
`agent-diff-note`.

For other packages: `agent-diff-agent-totals` and
`agent-diff-pane-totals` return the counts (the latter for the
repository the agent began in), `agent-diff-pane-repositories` and
`agent-diff-agent-repositories` those of each repository it changed,
`agent-diff-show-agent` opens an agent's diff, `agent-diff-agent-buffer`
prepares one without showing it, and `agent-diff-totals-changed-hook` runs when
the counts change. `agent-diff-file-notes-functions` are called with
a file's absolute name and return a string for its heading, or nil;
when what they would say changes, `agent-diff-redraw` draws the diff
buffers on screen again without running git.

## Troubleshooting

- **The header says `not watching files (fswatch?)`.** Install
  fswatch (`brew install fswatch`) and reopen the buffer.
- **No agent names, and turn and session stay `—`.** The hook is not
  installed. Run `~/.files/install_claude_hooks.sh`, check
  `~/.claude/agent-diff-hook.sh` exists, and start a new Claude Code
  session (an existing one may not pick the hooks up).
- **The totals are much bigger than the buffer.** Something is folded:
  the header line says how much, and the heading of each folded file
  has a reversed-colour block. `3` (`z3`) unfolds it all.
- **A file is credited to the wrong agent.** See the list of mistakes
  under [Agents](#agents).
- **The sidebar shows no totals after an Emacs restart.** The sidebar
  part comes from tmuxel's `tmuxel-sidebar-agent-functions`. It needs a
  tmuxel that has it, so update tmuxel (`M-x elpaca-update RET tmuxel`).

## Tests

```
source/zettapkg/run-tests.sh agent-diff
```

The tests make throwaway repositories and need `git`; the tests of live
watching also need `fswatch` and are skipped without it.

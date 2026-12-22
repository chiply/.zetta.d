# agent-panel

One coding agent, all of it, in a buffer. The tmuxel sidebar gives each
agent a row of three lines; this gives one agent a panel:

- its state and how long it has been in it, model, effort, cost, context
  used, the one-line summary of its last turn, and its directory;
- buttons to its terminal, its Org buffer, keeping that chat in a file,
  and its diff;
- **Note**: your line on the agent, edited in place; RET puts it on the
  pane (`@agent_note`), empty takes it away;
- **Your last prompt**;
- **Changes**: lines changed this turn and this session (agent-diff),
  the lines in the repository nobody reviewed, and the files the agent
  edited, latest first, each with its errors and warnings;
- **Subagents and background commands**, running ones first;
- **Kept chats**: the files `tmuxel-org-keep` made of this agent.

Each section title folds it. The panel follows the agent: after every
tmuxel reconcile it gets the agent's data again and shows what changed,
keeping your folds.

## Use

- `I` on an agent's row in the sidebar, or `, T I` to pick one by name
  (`agent-panel`).
- `g` (revert) brings the panel up to date at once; `q` closes it.

## How it is built

It is drawn with [vui](https://github.com/d12frosted/vui.el), a
React-style library on Emacs widgets. tmux owns the data, so the agent
is a prop: `agent-panel--data` describes it as a plist, and
`vui-update` hands each new one to the mounted panel. The folds are the
component's own state.

`vui-collapsible` and indented `vui-vstack`s are not used: in vui 1.3
and 1.4 an indented vstack inside another vstack renders nothing, and a
collapsible's body is one. The sections fold themselves.

## Options

| option | what |
|---|---|
| `agent-panel-task-count` | tasks listed (8) |
| `agent-panel-file-count` | edited files listed (12) |
| `agent-panel-file-notes-function` | a note on a file, such as its errors; zetta gives agent-diff's |
| `agent-panel-diff-function` | shows an agent's diff; zetta's opens it beside |

## Tests

`source/zettapkg/run-tests.sh agent-panel` (needs the vui and tmuxel
elpaca builds).

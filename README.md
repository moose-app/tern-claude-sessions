# claude-sessions

A block listing every Claude Code session on this machine and whether it
is **blocked** (waiting on a permission prompt or a question), **working**
or **idle**, with how long it has been so. Blocked sessions come first,
then working, then idle. Working sessions keep the order their turns started
in, newest first, so they don't swap at every tool call; blocked and idle
sessions show the most recently updated first. Under the table, a card shows
the selected session's directory, what you last asked, and the tool it is
running or the prompt it is waiting on.

Narrower than 72 columns, as a floating block usually is, the view is
compact so nothing moves as statuses change: the counts share a line with
the Active and History tabs (◆ blocked, ● working, ○ idle), and the
sessions are a list of a fixed height that scrolls itself, one mark, name
and time per row. Under 20 rows the card is left out.

### herdr layout

`l` in the block, or **Toggle Claude sessions herdr layout** in the palette,
switches between that classic layout (the default) and one like
[herdr](https://github.com/herdrdev/herdr)'s agent list; the choice is kept
(`layout` in the plugin's `kv.json`, `"classic"` or `"herdr"`). In the
herdr layout:

- Only sessions in an open Tern pane show. One outside Tern (its hook ran
  without `$TERN_PANE`, as in another terminal or in herdr) can't be told
  running from closed, so it doesn't show; History lists it.
- Sessions are grouped by project (a worktree in `.claude/worktrees/<name>`
  or `.worktrees/<name>` under its repository) and ordered by where their
  panes are: Tern session, tab, then left to right and top to bottom, each
  project where its first pane is. A status change never moves a row.
- The compact list has a quiet header per project, and each row is a Claude
  mark, the session's name, its age (`<1m`, `12m`, `3h`) and a status ring:
  hollow when idle, turning while it works, filled red when blocked.

- `↑`/`↓` (or `k`/`j`), `Home`/`End` move.
- `Enter` (or `o`, or a double click) focuses the session's pane.
- `r` reads the session files again (the block also does so every 2 seconds).
- `l` switches between the classic and the [herdr layout](#herdr-layout).
- **Show Claude sessions** in the palette, bound to `alt+shift+cmd+c`, floats
  the block over the top right of whichever tab you are in, bringing it from
  another tab or from where it was parked; run it again while the block has
  focus to park it.
- **Follow mode**: while the block floats, it moves to each tab you switch to,
  still floating and without taking focus, in the corner you last dragged it
  to and at the size you last gave it. In a split tab it floats over the pane
  holding that corner, so it sits in the tab's own corner; a pane smaller
  than the block squeezes it there without changing the size it comes back
  to. **Toggle Claude sessions following tabs** in the palette turns it off
  or on (on by default). Closing the tab it floats in opens it again in the
  tab you land on. Closing the block itself, or parking it, keeps it closed.
  When Tern's own **Picture in picture** (⌃⌘P) floats it, it moves to that
  corner too. In both cases the block stays hidden while Tern opens, sizes
  and moves it, and shows once it rests in its corner, about half a second
  later.
- **Claude sessions widget**: place it in the widget bar (palette › Edit
  widgets…) to see "1 blocked · 2 working", every session in its tooltip;
  clicking it shows the block. It renders on the host, so every window
  attached to that host shows its sessions. On a Tern whose host half has no
  widgets (0.9.13), the window half renders it from what the host writes to
  the plugin's data folder.
- **Status segment**: the widget bar's Plugin segments widget shows the same
  counts whichever pane has focus.

The states come from Claude Code hooks: `hook.sh` records each session's
latest event, and the `$TERN_PANE` it runs in, under
`~/.claude/tern-sessions/<session_id>/`. A session's title is the one
Claude Code gives its terminal, else your last prompt.

| Latest event | Status |
| --- | --- |
| `Notification` (`permission_prompt`, `elicitation_dialog`) | blocked |
| `UserPromptSubmit`, `PreToolUse`, `PostToolUse` | working |
| `Stop`, `SessionStart`, other `Notification`s | idle |
| `SessionEnd` | removed |

A session whose Tern pane has closed disappears; one outside Tern is
dropped a day after its last event (at once in the herdr layout). A session
that ended without `SessionEnd` (a crash, a closed terminal) leaves its
folder behind; the block removes it once it has been hidden for a day.
Pressing `Esc` mid-turn fires no hook, so a session in a Tern pane shows
idle once its pane has gone quiet for 5 seconds; one outside Tern shows
working until its next prompt. The window half shares which panes are busy,
and where each pane sits, in the plugin's data folder as `busy.json` and
`order.json`.

## History

`Tab` (or `2`, or the **History** button) shows the 50 most recently used
saved Claude Code sessions, grouped by project, the most recently used
project first. Sessions from Claude's desktop app, which saves its
transcripts in the same folder, are left out.
A session in a `.claude/worktrees/<name>` worktree groups under its
repository, with the worktree's name beside its branch. Each row shows the
session's name (yours, else Claude's title, else its last prompt), branch
and when it was last used; a dot marks one running now, and the selected
row's last prompt shows under the list.

- `Enter` (or `o`, or a double click) resumes the session in a new tab in
  its folder: `claude --resume <id>` in a login shell that stays when Claude
  exits. A session already running in a pane gets that pane instead. The
  block then switches to Active, where the session shows selected once
  Claude starts; if it can't resume (its folder is gone), it stays on
  History.
- `m` shows 50 more; `r` reads again; `Tab` (or `1`) goes back to Active.

`history.sh` reads the transcripts in `~/.claude/projects`: it lists the
newest by modified time and greps each for its folder, branch and titles,
so the plugin never loads a whole transcript. What it read is cached in the
plugin's data folder (`history-cache.json`) by modified time, so only new or
changed sessions are read again. History reads when you open it (at most
every 30 seconds) or press `r`, never in the background.

## Plan usage alerts

A toast tells you when a rate limit window of your Claude.ai plan (the
5-hour one, the weekly one, and per-model weekly ones where the plan has
them) first reaches 80%, 95% and 100%, with the time left until it resets.
Each threshold fires once per window and starts over when the window does.

![The block with the plan usage line](docs/usage-panel.png)

- The block's footer shows the same windows (`Usage  5h 2%  ·  week 0%  resets
  in 1h 52m`), yellow from 80% and red from 95%.
- The widget bar's Plugin segments widget shows `5h 2% · week 4%` beside the
  session counts, yellow from 80% and red from 95%; clicking it toasts where
  each window stands.
- **Show Claude plan usage** in the palette toasts where each window stands.
- **Toggle Claude plan usage alerts** turns the alerts off or on.
- Other thresholds: set `usage_thresholds` in the plugin's `kv.json`, for
  example `[50, 80, 90, 95]`.

The numbers come from Claude Code's status line, the only place it gives
them: `usage.sh` is a status line command that keeps the `rate_limits` it
is handed in `~/.claude/tern-sessions/usage.json` (nothing else of its
input) and passes the input on to the status line command you had, which
goes in `~/.claude/tern-sessions/usage-next`. They appear after the first
reply of a session, so usage shows when Claude Code is in use, and it
needs a Claude.ai plan (Pro, Max, Team), not an API key.

## Install

From the root of your clone of this repo, load the folder in place; Tern
reloads it on every save:

```sh
tern plugin link .
```

Then copy the hook where Claude Code can run it:

```sh
mkdir -p ~/.claude/hooks
cp hook.sh ~/.claude/hooks/tern-sessions.sh
chmod +x ~/.claude/hooks/tern-sessions.sh
```

and add it to `~/.claude/settings.json`, merging with any `hooks` you have:

```json
{
  "hooks": {
    "SessionStart":     [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/tern-sessions.sh SessionStart" }] }],
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/tern-sessions.sh UserPromptSubmit" }] }],
    "PreToolUse":       [{ "matcher": "*", "hooks": [{ "type": "command", "command": "~/.claude/hooks/tern-sessions.sh PreToolUse" }] }],
    "PostToolUse":      [{ "matcher": "*", "hooks": [{ "type": "command", "command": "~/.claude/hooks/tern-sessions.sh PostToolUse" }] }],
    "Notification":     [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/tern-sessions.sh Notification" }] }],
    "Stop":             [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/tern-sessions.sh Stop" }] }],
    "SessionEnd":       [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/tern-sessions.sh SessionEnd" }] }]
  }
}
```

Claude Code reads hook changes as it runs, so sessions already open show up
at their next event (a prompt or a tool call); no restart is needed. Set
`CLAUDE_TERN_SESSIONS` in both Claude Code's and Tern's environment to keep
the files somewhere else.

To get the plan usage alerts, install the status line command too. If you
already have a status line, keep its command in `usage-next` first:

```sh
cp usage.sh ~/.claude/hooks/tern-usage.sh
chmod +x ~/.claude/hooks/tern-usage.sh
mkdir -p ~/.claude/tern-sessions
# only if settings.json has a statusLine command that isn't this one yet:
cmd=$(jq -r '.statusLine.command // empty' ~/.claude/settings.json | grep -v tern-usage.sh)
[ -n "$cmd" ] && printf '%s\n' "$cmd" > ~/.claude/tern-sessions/usage-next
```

and set `"statusLine": { "type": "command", "command": "~/.claude/hooks/tern-usage.sh" }`
in `~/.claude/settings.json`.

For type-checking, `tern plugin types .` writes `tern.d.luau` here; add it
to `luau-lsp.types.definitionFiles`.

Before committing, run `pre-commit install` once ([pre-commit](https://pre-commit.com))
so [gitleaks](https://github.com/gitleaks/gitleaks) checks your staged changes
for secrets.

## Notes

- The hook's files hold your latest prompt and the tool input of each
  session (a command, a file path, an edit), in plain text and readable
  only by you, like Claude Code's own transcripts. A session's folder goes
  when it ends.
- The plugin also keeps every floating pane in the window flat, not only
  its own: Tern leans floats in 3D by default.

## License

MIT, see [LICENSE](LICENSE).

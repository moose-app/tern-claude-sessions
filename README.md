# claude-sessions

A plugin for [Tern](https://stencil.so/tern), the terminal multiplexer by
Stencil Labs ([source](https://github.com/stencil-hq/tern)). It lists every
[Claude Code](https://docs.claude.com/en/docs/claude-code) session on your
machine and shows which are **blocked** (waiting on a permission prompt or a
question), **working** or **idle**.

This is an independent project, not affiliated with or endorsed by Anthropic
or Stencil Labs. "Claude" and "Claude Code" are trademarks of Anthropic.

<img src="docs/file-tree-panel.png" width="300" alt="The Claude Sessions list docked under Tern's file tree">

The optional list under the file tree: each session's status, title and age.
Click one to jump to its pane.

## Features

- **Under the file tree:** a short, always visible list (optional).
- **Live list:** blocked sessions first, with how long each has been in its
  state, its directory, your last prompt and what it is running or asking.
- **Jump to a session:** focus its pane from the list.
- **History:** browse recent sessions and resume one in a new tab.
- **Plan usage alerts:** a toast at 80%, 95% and 100% of each rate limit window
  of a Claude.ai plan.
- **Widget and status segment:** session counts and plan usage at a glance.

![The plan usage line in the block's footer](docs/usage-panel.png)

## Requirements

- macOS 13 or later (Linux is untested; Windows is unsupported)
- Tern (tested with 1.0.3)
- Claude Code
- [`jq`](https://jqlang.org), for plan usage
- A Claude.ai Pro, Max or Team plan, for plan usage

## Install

### 1. The plugin

```sh
tern plugin install github.com/moose-app/tern-claude-sessions
```

### 2. The hook

The plugin learns each session's state from a Claude Code hook:

```sh
src="$(tern plugin dir)/claude-sessions"
mkdir -p ~/.claude/hooks
cp "$src/hook.sh" ~/.claude/hooks/tern-sessions.sh
chmod +x ~/.claude/hooks/tern-sessions.sh
```

Add it to `~/.claude/settings.json`, merging with any `hooks` you have:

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

Sessions already open appear at their next prompt or tool call.

### 3. Plan usage (optional)

Claude Code reports usage only to its status line command, so `usage.sh` takes
that slot and passes the input on to the command you had:

```sh
src="$(tern plugin dir)/claude-sessions"
cp "$src/usage.sh" ~/.claude/hooks/tern-usage.sh
chmod +x ~/.claude/hooks/tern-usage.sh
dir="${CLAUDE_TERN_SESSIONS:-$HOME/.claude/tern-sessions}"
mkdir -p "$dir"
# keep your current status line command, if any
cmd=$(jq -r '.statusLine.command // empty' ~/.claude/settings.json | grep -v tern-usage.sh)
[ -n "$cmd" ] && printf '%s\n' "$cmd" > "$dir/usage-next"
```

Then set this in `~/.claude/settings.json`:

```json
"statusLine": { "type": "command", "command": "~/.claude/hooks/tern-usage.sh" }
```

### Update

```sh
tern plugin install github.com/moose-app/tern-claude-sessions --force
```

Then repeat the `cp` commands above.

## Use

Run **Show Claude sessions** from the palette, or press `alt+shift+cmd+c`. The
block floats over the current tab; run it again while focused to park it.

| Key | Action |
| --- | --- |
| `↑` `↓` or `k` `j`, `Home`, `End` | Move |
| `Enter`, `o` or double click | Focus the session; in History, resume it |
| `Tab`, `1`, `2` | Switch between Active and History |
| `l` | Switch between the classic and herdr layouts |
| `r` | Refresh |
| `m` | Show more history |

The **herdr layout**, modeled on [herdr](https://github.com/herdrdev/herdr),
shows only sessions in open Tern panes, grouped by project and ordered by pane
position.

Other palette commands:

- **Toggle Claude sessions following tabs:** whether the floating block moves
  with you between tabs (on by default).
- **Toggle Claude sessions herdr layout**
- **Show Claude plan usage**
- **Toggle Claude plan usage alerts**

**Toggle Claude sessions under the file tree** (off by default) docks a short
list below Tern's file tree; click a session to focus its pane. It shows eight
at most, hides with the tree or side tabs, and relies on Tern's internal class
names, so a Tern update may break it.

To add the widget, choose *Edit widgets…* in the palette. The same counts and plan usage
show in the status bar through Tern's *Plugin segments* widget; click a segment
to show the sessions or each window's reset time.

![Status bar segments for sessions and plan usage, with the usage toast](docs/status-bar.png)

## Configuration

- `usage_thresholds` in the plugin's `kv.json` sets the alert percentages, for
  example `[50, 80, 90, 95]`.
- `CLAUDE_TERN_SESSIONS` moves the session files from
  `~/.claude/tern-sessions`. Set it for both Claude Code and Tern.

## Privacy

The plugin sends nothing over the network. For each session, the hook stores
your latest prompt, tool input (a command, file path or edit), Claude's last
reply and notification messages, in plain text readable only by you. A
session's folder is removed when it ends. History reads Claude Code's
transcripts in `~/.claude/projects`. The plugin's data folder holds session
titles and last prompts.

## Limitations

- Pressing `Esc` mid-turn fires no hook. A session in a Tern pane shows idle
  after 5 quiet seconds; one outside Tern shows working until its next prompt.
- A session that crashes in a Tern pane stays listed while the pane is open.
  Outside Tern it drops a day after its last event.
- While loaded, the plugin keeps all floating panes flat, not only its own.

## Uninstall

1. Remove the `tern-sessions.sh` hooks from `~/.claude/settings.json`.
2. If you set up plan usage, put your previous `statusLine` command back (it is
   in `~/.claude/tern-sessions/usage-next`) or remove the entry. If you set
   `CLAUDE_TERN_SESSIONS`, that folder replaces `~/.claude/tern-sessions` here
   and below.
3. Delete `~/.claude/hooks/tern-sessions.sh`, `~/.claude/hooks/tern-usage.sh`
   and `~/.claude/tern-sessions/`.
4. Run `tern plugin remove claude-sessions`.
5. Tern keeps the plugin's data. To delete it, remove
   `~/Library/Application Support/Tern/plugin-data/claude-sessions/` (on
   Linux, `~/.local/state/tern/plugin-data/claude-sessions/`).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a vulnerability, see
[SECURITY.md](SECURITY.md).

## License

Copyright 2026 Yaodong Yu. Licensed under the Apache License 2.0, see
[LICENSE](LICENSE). Third-party material is listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

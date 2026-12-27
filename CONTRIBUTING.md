# Contributing

Issues and pull requests are welcome. For a large change, open an issue first.

## Setup

```sh
git clone https://github.com/moose-app/tern-claude-sessions
cd tern-claude-sessions
tern plugin link .
pre-commit install
```

Tern reloads a linked plugin on every save. If you installed it before, run
`tern plugin remove claude-sessions` first.

The hooks run from `~/.claude/hooks`, so after editing them, copy from your
clone:

```sh
cp hook.sh ~/.claude/hooks/tern-sessions.sh
cp usage.sh ~/.claude/hooks/tern-usage.sh
```

For first-time setup, also edit `settings.json` as in
[Install](README.md#install).

[pre-commit](https://pre-commit.com) runs
[gitleaks](https://github.com/gitleaks/gitleaks) on your staged changes.

## Layout

| File | Purpose |
| --- | --- |
| `plugin.toml` | Manifest |
| `host.luau` | Host half: reads session files, draws the block |
| `window.luau` | Window half: commands, key binding, styles, alerts |
| `dock.luau`, `dock.css` | The list under the file tree |
| `hook.sh` | Claude Code hook that records session state |
| `usage.sh` | Status line command that records plan usage |
| `history.sh` | Lists and scans saved transcripts |

## Checks

- Run `shellcheck --severity=warning *.sh`.
- For Luau type checking, run `tern plugin types .` and add `tern.d.luau` to
  `luau-lsp.types.definitionFiles`.
- There are no automated tests, so try your change in Tern and say what you
  checked in the pull request.

## License

Contributions are licensed under the [Apache License 2.0](LICENSE).

#!/bin/sh
# A Claude Code hook: records each session's latest event where the Claude
# Sessions block reads it, ~/.claude/tern-sessions/<session_id>/.
#
#   state.json   the latest event, every time
#   prompt.json  the latest UserPromptSubmit (the last thing you asked)
#   start.json   the SessionStart (model, source)
#
# Each file is {"event", "ts", "pane", "input"}: `input` is the hook's own
# JSON, `pane` is $TERN_PANE when Claude Code runs in a Tern pane.
# SessionEnd removes the session's folder. It prints nothing: a
# SessionStart or UserPromptSubmit hook's stdout would reach the model.
#
# Usage, from settings.json: hook.sh EVENT_NAME

# What it records holds your prompts and commands: only you can read it.
umask 077

event=${1:-unknown}
root=${CLAUDE_TERN_SESSIONS:-$HOME/.claude/tern-sessions}
input=$(cat)

sid=$(printf '%s' "$input" | grep -o '"session_id" *: *"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/')
case $sid in
'' | *[!A-Za-z0-9_-]*) exit 0 ;;
esac
dir=$root/$sid

if [ "$event" = SessionEnd ]; then
	rm -rf "$dir"
	exit 0
fi

# Tool results and large tool inputs (a Write's whole file) aren't needed.
if [ "$event" = PostToolUse ] || [ ${#input} -gt 65536 ] || [ -z "$input" ]; then
	input='{}'
fi

mkdir -p "$dir" || exit 0
tmp=$dir/.state.$$
printf '{"event":"%s","ts":%s,"pane":"%s","input":%s}\n' \
	"$event" "$(date +%s)" "${TERN_PANE:-}" "$input" >"$tmp" || exit 0
case $event in
UserPromptSubmit) cp "$tmp" "$dir/prompt.json" ;;
SessionStart) cp "$tmp" "$dir/start.json" ;;
esac
mv "$tmp" "$dir/state.json"
exit 0

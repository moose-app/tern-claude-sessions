#!/bin/sh
# A Claude Code status line command: records your plan's rate limit usage
# where the Claude Sessions plugin reads it, ~/.claude/tern-sessions/usage.json,
#
#   {"ts": 1738425000, "windows": {"five_hour": {"used_percentage": 23.5,
#     "resets_at": 1738425600}, "seven_day": {...}}}
#
# Claude Code hands every status line command a JSON document on stdin, with
# a `rate_limits` field for Claude.ai subscribers (after the first reply of a
# session). Only those windows are kept, nothing else of the document.
#
# Claude Code has one status line, so this one passes the document on to the
# command you had: put it in ~/.claude/tern-sessions/usage-next (or in
# $CLAUDE_TERN_USAGE_NEXT) and its output is what the status line shows.
#
# Usage, from settings.json: "statusLine": {"type": "command",
#   "command": "~/.claude/hooks/tern-usage.sh"}

# This script run by itself, as the "next" command: stop, there is nothing
# left to pass on to.
[ -n "${CLAUDE_TERN_USAGE_ACTIVE:-}" ] && exit 0
CLAUDE_TERN_USAGE_ACTIVE=1
export CLAUDE_TERN_USAGE_ACTIVE

root=${CLAUDE_TERN_SESSIONS:-$HOME/.claude/tern-sessions}
input=$(cat)

# The flat {"used_percentage":..,"resets_at":..} objects of the plan's
# windows: five_hour, seven_day and per-model seven_day_* ones.
windows=$(printf '%s' "$input" | tr -d '\n' |
	grep -oE '"(five_hour|seven_day[A-Za-z0-9_]*)" *: *\{[^{}]*"used_percentage"[^{}]*\}' |
	paste -sd, -)

# Only what this script writes is private; the command it passes the input on
# to keeps the umask it always had.
if [ -n "$windows" ] && (umask 077 && mkdir -p "$root"); then
	(
		umask 077
		tmp=$root/.usage.$$
		json=$(printf '{"ts":%s,"windows":{%s}}' "$(date +%s)" "$windows")
		# Every session runs this, each with its own snapshot: merge into what
		# is there, so a stale session can't bring back an expired window, lower
		# a window's percentage or drop a window it doesn't carry. Reset times
		# within 600 s are the same window: how they are reported jitters. Best
		# effort: there is no lock, and the next update repairs a lost write.
		if command -v jq >/dev/null 2>&1 && [ -r "$root/usage.json" ]; then
			merged=$(printf '%s' "$json" | jq -c --slurpfile old "$root/usage.json" --argjson now "$(date +%s)" '
				def live: (. // {}) | with_entries(select(.value | type == "object" and (.resets_at // 0) > $now));
				(.windows | live) as $n
				| ($old[0].windows | live) as $o
				| .windows = (reduce ($n | keys[]) as $k ($o;
					.[$k] = (if ((.[$k].resets_at // 0) - $n[$k].resets_at | fabs) <= 600 and (.[$k].used_percentage // 0) > ($n[$k].used_percentage // 0)
						then .[$k] else $n[$k] end)))' 2>/dev/null) && json=$merged
		fi
		printf '%s\n' "$json" >"$tmp" && mv "$tmp" "$root/usage.json" || rm -f "$tmp"
	)
fi

next=${CLAUDE_TERN_USAGE_NEXT:-}
if [ -z "$next" ] && [ -r "$root/usage-next" ]; then
	next=$(cat "$root/usage-next")
fi
if [ -n "$next" ]; then
	printf '%s' "$input" | sh -c "$next"
fi
exit 0

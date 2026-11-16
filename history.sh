#!/bin/sh
# Reads Claude Code's saved sessions for the History view, without loading
# whole transcripts into the plugin.
#
#   history.sh list N        the N newest transcripts: "MTIME<tab>PATH" lines
#   history.sh scan FILE...  one JSON object per transcript: its path plus the
#                            first cwd and gitBranch and the last agentName,
#                            aiTitle and lastPrompt records
#
# The fields are copied as JSON members straight from the transcript, so
# they need no escaping here. A transcript with no cwd (no turn yet) is left
# out.

root=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects
tab=$(printf '\t')
str='"([^"\\]|\\.)*"'

case $1 in
list)
	n=${2:-25}
	set -- "$root"/*/*.jsonl
	[ -e "$1" ] || exit 0
	{ stat -f "%m$tab%N" "$@" 2>/dev/null || stat -c "%Y$tab%n" "$@"; } | sort -rn | head -n "$n"
	;;
scan)
	shift
	for f in "$@"; do
		cwd=$(grep -m 1 -o -E "\"cwd\":$str" "$f")
		[ -n "$cwd" ] || continue
		branch=$(grep -m 1 -o -E "\"gitBranch\":$str" "$f")
		name=$(grep -o -E "\"agentName\":$str" "$f" | tail -n 1)
		title=$(grep -o -E "\"aiTitle\":$str" "$f" | tail -n 1)
		prompt=$(grep -o -E "\"lastPrompt\":$str" "$f" | tail -n 1)
		path=$(printf '%s' "$f" | sed 's/\\/\\\\/g; s/"/\\"/g')
		printf '{"path":"%s"' "$path"
		for m in "$cwd" "$branch" "$name" "$title" "$prompt"; do
			[ -n "$m" ] && printf ',%s' "$m"
		done
		printf '}\n'
	done
	;;
*)
	echo "usage: history.sh list N | scan FILE..." >&2
	exit 2
	;;
esac

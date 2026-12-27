--!strict
-- The `sessions` block, two views:
--
-- Active: every running Claude Code session on this machine, read from the
-- files `hook.sh` keeps in ~/.claude/tern-sessions, and whether each is
-- working, blocked on you (a permission prompt or a question) or idle.
--
-- History: the most recently used saved sessions, grouped by project, read
-- by `history.sh` from Claude Code's transcripts and cached by modified time.
-- Resuming one opens a new tab in its folder running `claude --resume`.
--
-- Keys: Tab (or 1/2) switches views, ↑/↓ (or k/j) move, Home/End jump,
-- Enter (or o, or a double click) focuses the session's pane or resumes it,
-- r reads again, m shows more history.

local ui = tern.ui

local POLL_MS = 2000
local MAX_BYTES = 256 * 1024
local HOME = tern.getenv("HOME") or ""
local ROOT = tern.getenv("CLAUDE_TERN_SESSIONS") or (HOME .. "/.claude/tern-sessions")
-- A session that left no SessionEnd (a crash, a closed terminal) outside
-- Tern is dropped after this long without an event.
local STALE_S = 24 * 3600
-- The widget's view, for the window half's status segment (and its widget,
-- where this host half has none: Tern 0.9.13 had no host widgets).
local WIDGET_FILE = tern.plugin.data .. "/widget.json"
-- The sessions under the file tree, for the window half's docked panel.
local PANEL_FILE = tern.plugin.data .. "/panel.json"
local HOST_WIDGETS = tern.chrome ~= nil and tern.chrome.widget ~= nil
-- The block's last size in cells, for the window half, and when the window
-- half last moved it: resizes within MOVE_SETTLE_S of a move are the layout's.
local SIZE_FILE = tern.plugin.data .. "/size.json"
local MOVED_FILE = tern.plugin.data .. "/moved.json"
local MOVE_SETTLE_S = 2
-- The block's size at every resize, for the window half to wait on.
local SHAPE_FILE = tern.plugin.data .. "/shape.json"
-- History: how many sessions it shows at first and each `m` adds, the
-- script that reads transcripts, and what it read last, by modified time.
local PAGE = 50
local HISTORY_SH = tern.plugin.dir .. "/history.sh"
local CACHE_FILE = tern.plugin.data .. "/history-cache.json"
-- Opening History reads again when the last read is older than this.
local HISTORY_FRESH_S = 30
local SCRIPT_TIMEOUT_MS = 60 * 1000

-- `tern` by name first, then where the app keeps it: a daemon started by
-- launchd often has a PATH without ~/.local/bin.
local TERN = {
	"tern",
	HOME .. "/.local/bin/tern",
	"/Applications/Tern.app/Contents/MacOS/tern",
	"/usr/local/bin/tern",
	"/usr/bin/tern",
}

type Status = "blocked" | "working" | "idle"

type Session = {
	id: string,
	status: Status,
	event: string,
	since: number,
	-- When its current turn started (its last prompt), for a steady order.
	started: number,
	cwd: string,
	project: string,
	title: string,
	model: string?,
	pane: number?,
	-- The project it groups under, and where its pane sits (lower first).
	group: string,
	pos: number,
	prompt: string?,
	-- What it is doing or waiting on: the tool it runs, the notification.
	doing: string?,
	-- Its last reply, when the Stop hook sends one.
	reply: string?,
}

-- A saved session, from its transcript.
type Hist = {
	id: string,
	mtime: number,
	cwd: string,
	-- The project it groups under: its folder, or the repository a
	-- `.claude/worktrees/<name>` worktree belongs to.
	root: string,
	worktree: string?,
	branch: string?,
	title: string,
	prompt: string?,
}

type Group = { root: string, label: string, items: { Hist } }

type View = "active" | "history"

type State = {
	cx: BlockCx,
	view: View,
	sessions: { Session },
	cursor: string?,
	hcursor: string?,
	-- The window key of the last event, so a resumed session's tab opens there.
	window: string?,
	-- A session resumed from History, to select in Active once it shows up
	-- there (its first hook event comes a moment after its tab opens).
	pending: string?,
}

-- A pane ID survives Restart; the state object identifies this block run.
local running: { [number]: State } = {}

-- Every session, read by one loop that feeds the widget and every open block.
local latest: { Session } = {}
local problem: string? = nil
-- What the widget showed last, so windows only hear a change.
local widget_shown: string? = nil
local panel_shown: string? = nil

-- History, shared by every open block.
local history = {
	limit = PAGE,
	loading = false,
	groups = {} :: { Group },
	-- Every shown session in display order, for the cursor.
	flat = {} :: { Hist },
	-- How many transcripts there are beyond the ones shown.
	more = false,
	scanned = nil :: number?,
	problem = nil :: string?,
}
-- What `history.sh scan` found per transcript path, with the modified time
-- it read; false for a transcript with no turn yet.
local cache: { [string]: { mtime: number, raw: any } } = {}

local RANK: { [Status]: number } = { blocked = 1, working = 2, idle = 3 }
local TONE: { [Status]: string } = { blocked = "error", working = "success", idle = "muted" }
-- One cell wide whatever the status, so a status change never moves a column.
local MARK: { [Status]: string } = { blocked = "◆", working = "●", idle = "○" }

-- Narrower than this, the block drops the stat tiles and wide columns for a
-- header line and a mark per row, so nothing wraps or drops out as statuses
-- change. Shorter than CARD_ROWS, it drops the selected session's card, so
-- the view fits without scrolling (a scrolled view slides as rows change).
local COMPACT_COLS = 72
local CARD_ROWS = 20

-- The list's layout, from the store both halves share (the palette's
-- "Toggle Claude sessions herdr layout" sets it, or the block's `l` key):
-- "classic", the default, lists every session, blocked first; "herdr" lists
-- the sessions in open Tern panes by where they are, under a header per
-- project, as herdr does.
local function herdr_layout(): boolean
	local ok, v = pcall(tern.kv.get, "layout")
	return ok and v == "herdr"
end

local function retire(state: State)
	if running[state.cx.pane] == state then
		running[state.cx.pane] = nil
	end
	state.sessions = {}
end

local function alive(state: State): boolean
	if running[state.cx.pane] ~= state then
		return false
	end
	for _, p in tern.pane.list() do
		if p.pane == state.cx.pane then
			return true
		end
	end
	retire(state)
	return false
end

-- A record `hook.sh` wrote, or nil when it is missing or unreadable.
local function record(dir: string, name: string): { [string]: any }?
	local path = dir .. "/" .. name
	if not tern.fs.exists(path) then
		return nil
	end
	local ok, data = pcall(function()
		return tern.json.decode(tern.fs.read(path, MAX_BYTES))
	end)
	if ok and type(data) == "table" then
		return data
	end
	return nil
end

local function str(v: any): string?
	return if type(v) == "string" and v ~= "" then v else nil
end

local function one_line(text: string, max: number): string
	local line = string.gsub(text, "%s+", " ")
	line = string.match(line, "^ ?(.-) ?$") or line
	if utf8.len(line) and (utf8.len(line) :: number) > max then
		return string.sub(line, 1, (utf8.offset(line, max) or max + 1) - 1) .. "…"
	end
	return line
end

-- Claude Code titles its terminal with the session's topic after a spinner
-- or a `✳`; "Claude Code" until it has one.
local function topic(title: string?): string?
	if not title then
		return nil
	end
	local t = string.match(title, "^%s*(.-)%s*$") or ""
	local mark, rest = string.match(t, "^(%S+)%s+(.+)$")
	if mark and rest and utf8.len(mark) == 1 and not string.find(mark, "%w") then
		t = rest
	end
	if t == "" or t == "Claude Code" or string.find(t, "@", 1, true) then
		return nil
	end
	return t
end

local function tilde(path: string): string
	if HOME ~= "" and string.sub(path, 1, #HOME) == HOME then
		return "~" .. string.sub(path, #HOME + 1)
	end
	return path
end

-- The status the latest event implies.
local function status_of(event: string, input: { [string]: any }): Status
	if event == "Notification" then
		local kind = str(input.notification_type)
		if kind == "permission_prompt" or kind == "elicitation_dialog" then
			return "blocked"
		elseif kind == nil and string.find(string.lower(str(input.message) or ""), "permission", 1, true) then
			return "blocked"
		end
		return "idle"
	elseif event == "Stop" or event == "SessionStart" then
		return "idle"
	end
	return "working"
end

local function doing_of(event: string, input: { [string]: any }): string?
	if event == "PreToolUse" or event == "PostToolUse" then
		local tool = str(input.tool_name)
		local args = if type(input.tool_input) == "table" then input.tool_input else {}
		local what = str(args.description) or str(args.command) or str(args.file_path) or str(args.pattern)
		if tool and what then
			return tool .. " · " .. one_line(what, 80)
		end
		return tool
	elseif event == "Notification" then
		return str(input.message)
	end
	return nil
end

-- The panes the window half last saw as not busy (its busy.json). Only it
-- can tell; with no file, no pane counts as quiet.
local BUSY_FILE = tern.plugin.data .. "/busy.json"
-- How long a working status stands before a quiet pane overrides it: a tool
-- call can leave the pane quiet for a moment between hooks.
local QUIET_GRACE_S = 5
local function quiet_panes(): { [number]: boolean }
	local quiet: { [number]: boolean } = {}
	local ok, data = pcall(function()
		return tern.json.decode(tern.fs.read(BUSY_FILE, 64 * 1024))
	end)
	if ok and type(data) == "table" then
		for k, v in data do
			local pane = tonumber(k)
			if pane and v == false then
				quiet[pane] = true
			end
		end
	end
	return quiet
end

-- Where each pane sits, as the window half last wrote it (order.json): its
-- position counting through Tern sessions, their tabs and each tab's panes.
local ORDER_FILE = tern.plugin.data .. "/order.json"
local function pane_order(): { [number]: number }
	local order: { [number]: number } = {}
	local ok, data = pcall(function()
		return tern.json.decode(tern.fs.read(ORDER_FILE, 64 * 1024))
	end)
	if ok and type(data) == "table" then
		for k, v in data do
			local pane, pos = tonumber(k), tonumber(v)
			if pane and pos then
				order[pane] = pos
			end
		end
	end
	return order
end

-- The project a session groups under: its folder's name, or the repository's
-- for a worktree in `<repo>/.claude/worktrees/<name>` or `<repo>/.worktrees/<name>`.
local function group_of(cwd: string): string
	local root = string.match(cwd, "^(.-)/%.claude/worktrees/[^/]+")
		or string.match(cwd, "^(.-)/%.worktrees/[^/]+")
		or cwd
	return string.match(root, "([^/]+)/*$") or "?"
end

-- Every session's latest state, keyed by the pane it runs in; one session
-- per pane, the newest, since a pane can only run one at a time.
local function load(): { Session }
	local panes: { [number]: PaneInfo } = {}
	for _, p in tern.pane.list() do
		panes[p.pane] = p
	end
	local herdr = herdr_layout()
	local quiet = quiet_panes()
	local order = if herdr then pane_order() else {}
	local now = os.time()
	local by_pane: { [number]: Session } = {}
	local out: { Session } = {}
	local ok, names = pcall(tern.fs.list, ROOT)
	if not ok then
		return out
	end
	for _, id in names :: { string } do
		local dir = ROOT .. "/" .. id
		local state = record(dir, "state.json")
		if not state then
			continue
		end
		local input: { [string]: any } = if type(state.input) == "table" then state.input else {}
		local event = str(state.event) or "?"
		local since = tonumber(state.ts) or now
		local pane = tonumber(state.pane)
		local info = if pane then panes[pane] else nil
		-- A Tern pane that is gone took its session with it. Elsewhere only
		-- time tells, so the classic layout keeps such a session a day; the
		-- herdr one shows only sessions in open Tern panes, as herdr shows only
		-- its own panes.
		if (pane and not info) or (not pane and (herdr or now - since > STALE_S)) then
			-- A session that ended without SessionEnd (a crash, a closed
			-- terminal) leaves its folder behind. Once it has been hidden a day,
			-- remove it. Not sooner: a pane missing from one listing (a daemon
			-- restart) must not lose a live session.
			if now - since > STALE_S and string.match(id, "^[%w_-]+$") then
				pcall(tern.fs.remove, dir)
			end
			continue
		end
		local start = record(dir, "start.json")
		local start_input = if start and type(start.input) == "table" then start.input else {}
		local asked = record(dir, "prompt.json")
		local prompt = if asked and type(asked.input) == "table" then str(asked.input.prompt) else nil
		-- When this turn started: the prompt's time, else the session's start.
		local started = (if asked then tonumber(asked.ts) else nil)
			or (if start then tonumber(start.ts) else nil)
			or since
		local cwd = str(input.cwd) or str(start_input.cwd) or (if info then info.cwd else nil) or ""
		local project = string.match(cwd, "([^/]+)/*$") or "?"
		local model = start_input.model
		local status = status_of(event, input)
		-- A turn stopped with Esc fires no hook: its pane says it's quiet.
		if status == "working" and pane and quiet[pane] and now - since >= QUIET_GRACE_S then
			status = "idle"
		end
		local session: Session = {
			id = id,
			status = status,
			event = event,
			since = since,
			started = started,
			cwd = cwd,
			project = project,
			title = topic(if info then info.title else nil)
				or (if prompt then one_line(prompt, 60) else nil)
				or project,
			model = if type(model) == "table" then str(model.display_name) or str(model.id) else str(model),
			pane = if info then pane else nil,
			group = group_of(cwd),
			pos = (if pane then order[pane] else nil) or math.huge,
			prompt = prompt,
			doing = doing_of(event, input),
			reply = if event == "Stop" then str(input.last_assistant_message) else nil,
		}
		if pane then
			local other = by_pane[pane]
			if other == nil or other.since < since then
				by_pane[pane] = session
			end
		else
			table.insert(out, session)
		end
	end
	for _, s in by_pane do
		table.insert(out, s)
	end
	if herdr then
		-- By where the panes are, as herdr orders its agents: one group per
		-- project, the groups in the order of their first pane, and in a group
		-- the order of the panes (Tern session, tab, then left to right and
		-- top to bottom). A status change never moves a row; the ring at its
		-- end shows it. Panes the window half hasn't placed yet go last, by id.
		local first: { [string]: number } = {}
		for _, s in out do
			first[s.group] = math.min(first[s.group] or math.huge, s.pos)
		end
		table.sort(out, function(a, b)
			if a.group ~= b.group then
				if first[a.group] ~= first[b.group] then
					return first[a.group] < first[b.group]
				end
				return a.group < b.group
			elseif a.pos ~= b.pos then
				return a.pos < b.pos
			end
			return (a.pane or 0) < (b.pane or 0)
		end)
		return out
	end
	-- Classic: blocked first, then working, then idle. A working session's
	-- events come every few seconds (each tool call), so working sessions
	-- keep the order their turns started in, newest first, and only change
	-- places when a turn starts. Blocked and idle sessions change rarely: the
	-- most recent first.
	local function key(s: Session): number
		return if s.status == "working" then s.started else s.since
	end
	table.sort(out, function(a, b)
		if a.status ~= b.status then
			return RANK[a.status] < RANK[b.status]
		elseif key(a) ~= key(b) then
			return key(a) > key(b)
		end
		-- Same second: by id, so equal rows don't swap between reads.
		return a.id < b.id
	end)
	return out
end

-- How long ago `t` was, compactly: `40s` (`<1m` in the herdr layout), `12m`,
-- `5h`, `3d`.
local function age(t: number): string
	local s = math.max(0, os.time() - t)
	if s < 60 then
		return if herdr_layout() then "<1m" else s .. "s"
	elseif s < 3600 then
		return s // 60 .. "m"
	elseif s < 86400 then
		return s // 3600 .. "h"
	end
	return s // 86400 .. "d"
end

local function index_of(state: State): number
	for i, s in state.sessions do
		if s.id == state.cursor then
			return i
		end
	end
	return 0
end

local function reload()
	local ok, result = pcall(load)
	if ok then
		latest = result
		problem = nil
	else
		problem = tostring(result)
	end
end

local function sync(state: State)
	state.sessions = latest
	if state.pending then
		for _, s in state.sessions do
			if s.id == state.pending then
				state.cursor = s.id
				state.pending = nil
				break
			end
		end
	end
	if index_of(state) == 0 then
		state.cursor = if state.sessions[1] then state.sessions[1].id else nil
	end
end

local function count(sessions: { Session }, status: Status): number
	local n = 0
	for _, s in sessions do
		if s.status == status then
			n += 1
		end
	end
	return n
end

-- The widget bar's button: what needs you, the sessions in its tooltip, and a
-- click that shows the panel.
local function widget_view(): WidgetView
	local blocked, working, idle = count(latest, "blocked"), count(latest, "working"), count(latest, "idle")
	local parts: { string } = {}
	if blocked > 0 then
		table.insert(parts, blocked .. " blocked")
	end
	if working > 0 then
		table.insert(parts, working .. " working")
	end
	if #parts == 0 then
		table.insert(parts, if idle > 0 then idle .. " idle" else "no sessions")
	end
	local lines: { string } = {}
	for _, s in latest do
		table.insert(lines, s.status .. "  " .. s.title .. "  (" .. s.project .. ")")
	end
	return {
		text = table.concat(parts, " · "),
		tone = if blocked > 0 then "error" elseif working > 0 then "success" else "muted",
		title = if #lines > 0 then table.concat(lines, "\n") else "No Claude Code sessions",
		command = "plugin.claude-sessions.open",
	}
end

local function write_panel()
	local rows: { any } = {}
	for _, s in latest do
		-- No seconds: the panel redraws only when a row changes.
		local ago = if os.time() - s.since < 60 then "now" else age(s.since)
		table.insert(rows, { status = s.status, title = s.title, project = s.project, age = ago, pane = s.pane })
	end
	local text = tern.json.encode({ rows = rows })
	if text ~= panel_shown and pcall(tern.fs.write, PANEL_FILE, text) then
		panel_shown = text
	end
end

-- One loop for the plugin's life: it re-reads the files, refreshes the widget
-- when what it shows changed, and re-renders open blocks (their ages tick).
local function tick()
	reload()
	write_panel()
	local view = widget_view()
	local shown = view.text .. "\0" .. (view.tone or "") .. "\0" .. (view.title or "")
	if shown ~= widget_shown then
		widget_shown = shown
		-- The window half's status segment reads this, and its widget does
		-- where this host half has none. The host widget renders again here.
		local file: { [string]: any } = table.clone(view)
		file.host_widget = HOST_WIDGETS
		pcall(tern.fs.write, WIDGET_FILE, tern.json.encode(file))
		if HOST_WIDGETS then
			tern.chrome.refresh()
		end
	end
	for _, state in running do
		if alive(state) then
			sync(state)
			state.cx:render()
		end
	end
	tern.timer(POLL_MS, tick)
end

-- Runs `tern ARGS`, trying each place `tern` may be installed; `failed`
-- names what went wrong in the toast when it exits non-zero.
local function run_tern(args: { string }, cx: BlockCx, failed: string)
	for _, bin in TERN do
		if bin == "tern" or tern.fs.exists(bin) then
			local argv: { string } = { bin }
			for _, a in args do
				table.insert(argv, a)
			end
			local ok = pcall(function()
				tern.process.run(argv, { timeout_ms = 5000 }, function(result: ProcessResult, _)
					if result.status ~= 0 then
						cx:toast("error", failed, result.stderr)
					end
				end)
			end)
			if ok then
				return
			end
		end
	end
	cx:toast("error", "Tern's command line is not on this machine's PATH")
end

local function focus_pane(pane: number, cx: BlockCx)
	run_tern({ "focus", tostring(pane) }, cx, "Could not focus the session's pane")
end

-- History.

-- The repository a `<repo>/.claude/worktrees/<name>` folder belongs to.
local function project_of(cwd: string): (string, string?)
	local repo, name = string.match(cwd, "^(.-)/%.claude/worktrees/([^/]+)")
	if repo and name then
		return repo, name
	end
	return cwd, nil
end

-- A saved session from what `history.sh scan` printed for it.
local function hist_of(path: string, mtime: number, raw: { [string]: any }): Hist?
	local id = string.match(path, "([%w%-]+)%.jsonl$")
	local cwd = str(raw.cwd)
	if not id or not cwd then
		return nil
	end
	local root, worktree = project_of(cwd)
	local prompt = str(raw.lastPrompt)
	local branch = str(raw.gitBranch)
	return {
		id = id,
		mtime = mtime,
		cwd = cwd,
		root = root,
		worktree = worktree,
		branch = if branch == "HEAD" then nil else branch,
		title = str(raw.agentName) or str(raw.aiTitle) or (if prompt then one_line(prompt, 70) else "(untitled)"),
		prompt = prompt,
	}
end

-- Groups by project, the most recently used project first.
local function regroup(items: { Hist })
	local by_root: { [string]: Group } = {}
	local groups: { Group } = {}
	for _, h in items do
		local g = by_root[h.root]
		if not g then
			g = { root = h.root, label = string.match(h.root, "([^/]+)/*$") or h.root, items = {} }
			by_root[h.root] = g
			table.insert(groups, g)
		end
		table.insert(g.items, h)
	end
	-- Items arrive newest first, so each group's first item is its newest.
	table.sort(groups, function(a, b)
		return a.items[1].mtime > b.items[1].mtime
	end)
	local flat: { Hist } = {}
	for _, g in groups do
		for _, h in g.items do
			table.insert(flat, h)
		end
	end
	history.groups = groups
	history.flat = flat
end

local function render_all()
	for _, state in running do
		if alive(state) then
			state.cx:render()
		end
	end
end

local function save_cache()
	pcall(tern.fs.write, CACHE_FILE, tern.json.encode(cache))
end

local function load_cache()
	local ok, data = pcall(function()
		return tern.json.decode(tern.fs.read(CACHE_FILE, 4 * 1024 * 1024))
	end)
	if ok and type(data) == "table" then
		for path, entry in data do
			if type(path) == "string" and type(entry) == "table" and tonumber(entry.mtime) then
				cache[path] = { mtime = tonumber(entry.mtime) :: number, raw = entry.raw }
			end
		end
	end
end

local function history_failed(text: string)
	history.loading = false
	history.problem = text
	render_all()
end

-- Lists the newest transcripts, scans only those new or changed since the
-- cache saw them, then regroups. Runs in the background.
local function load_history()
	if history.loading then
		return
	end
	history.loading = true
	render_all()
	local function finish(listed: { { path: string, mtime: number } })
		local items: { Hist } = {}
		local keep: { [string]: { mtime: number, raw: any } } = {}
		for i, f in listed do
			local entry = cache[f.path]
			if i <= history.limit and entry and type(entry.raw) == "table" then
				local h = hist_of(f.path, f.mtime, entry.raw)
				if h then
					table.insert(items, h)
				end
			end
			if entry then
				keep[f.path] = entry
			end
		end
		cache = keep
		save_cache()
		history.more = #listed > history.limit
		history.loading = false
		history.problem = nil
		history.scanned = os.time()
		regroup(items)
		render_all()
	end
	local ok, err = pcall(function()
		tern.process.run(
			{ "/bin/sh", HISTORY_SH, "list", tostring(history.limit + 1) },
			{ timeout_ms = SCRIPT_TIMEOUT_MS },
			function(result: ProcessResult, _)
				if result.status ~= 0 then
					history_failed("Could not list sessions: " .. one_line(result.stderr, 120))
					return
				end
				local listed: { { path: string, mtime: number } } = {}
				local stale: { string } = { "/bin/sh", HISTORY_SH, "scan" }
				for line in string.gmatch(result.stdout, "[^\n]+") do
					local mtime, path = string.match(line, "^(%d+)\t(.+)$")
					if mtime and path then
						local m = tonumber(mtime) :: number
						table.insert(listed, { path = path, mtime = m })
						local entry = cache[path]
						if not entry or entry.mtime ~= m then
							table.insert(stale, path)
						end
					end
				end
				if #stale == 3 then
					finish(listed)
					return
				end
				tern.process.run(stale, { timeout_ms = SCRIPT_TIMEOUT_MS }, function(scan: ProcessResult, _)
					if scan.status ~= 0 then
						history_failed("Could not read sessions: " .. one_line(scan.stderr, 120))
						return
					end
					local mtimes: { [string]: number } = {}
					for _, f in listed do
						mtimes[f.path] = f.mtime
					end
					-- A transcript with no turn yet prints nothing; remember that too.
					for i = 4, #stale do
						cache[stale[i]] = { mtime = mtimes[stale[i]], raw = false }
					end
					for line in string.gmatch(scan.stdout, "[^\n]+") do
						local decoded, raw = pcall(tern.json.decode, line)
						if decoded and type(raw) == "table" and type(raw.path) == "string" and mtimes[raw.path] then
							cache[raw.path] = { mtime = mtimes[raw.path], raw = raw }
						end
					end
					finish(listed)
				end)
			end
		)
	end)
	if not ok then
		history_failed("Could not start history.sh: " .. tostring(err))
	end
end

local function hindex_of(state: State): number
	for i, h in history.flat do
		if h.id == state.hcursor then
			return i
		end
	end
	return 0
end

-- The running session with this id, when one is.
local function live(id: string): Session?
	for _, s in latest do
		if s.id == id then
			return s
		end
	end
	return nil
end

-- Opens a new tab in the session's folder running `claude --resume`; a
-- session already running in a pane gets that pane instead, since two
-- processes would write one transcript. True when it opened or focused the
-- session, so the block can show it in Active.
local function resume(state: State, h: Hist, cx: BlockCx): boolean
	local running_now = live(h.id)
	if running_now and running_now.pane then
		focus_pane(running_now.pane, cx)
		return true
	elseif running_now then
		cx:toast("info", "This session is running outside Tern", tilde(running_now.cwd))
		return false
	elseif not tern.fs.exists(h.cwd) then
		cx:toast("error", "The session's folder is gone", tilde(h.cwd))
		return false
	end
	-- A login shell, for the PATH that finds `claude`; it stays when Claude exits.
	local shell = tern.getenv("SHELL") or "/bin/zsh"
	local args: { string } = { "new", "tab" }
	if state.window and state.window ~= "" then
		table.insert(args, "--window")
		table.insert(args, state.window)
	end
	for _, a in { "--cwd", h.cwd, "--", shell, "-l", "-c", "claude --resume " .. h.id .. "; exec " .. shell .. " -l" } do
		table.insert(args, a)
	end
	run_tern(args, cx, "Could not open a tab for the session")
	return true
end

local function show_history(state: State)
	state.view = "history"
	if history.scanned == nil or os.time() - history.scanned > HISTORY_FRESH_S then
		load_history()
	end
end

local function activate(state: State, cx: BlockCx)
	if state.view == "history" then
		local h = history.flat[hindex_of(state)]
		-- Resumed: History has done its part, so show Active, where the session
		-- appears (selected) once Claude starts. A failure stays on History,
		-- beside its toast.
		if h and resume(state, h, cx) then
			state.view = "active"
			state.pending = h.id
			sync(state)
			cx:save()
		end
		return
	end
	local s = state.sessions[index_of(state)]
	if not s then
		return
	elseif s.pane then
		focus_pane(s.pane, cx)
	else
		cx:toast("info", "This session runs outside Tern", tilde(s.cwd))
	end
end

local function move(state: State, to: number)
	if state.view == "history" then
		local h = history.flat[math.clamp(to, 1, math.max(1, #history.flat))]
		if h then
			state.hcursor = h.id
		end
		return
	end
	local s = state.sessions[math.clamp(to, 1, math.max(1, #state.sessions))]
	if s then
		state.cursor = s.id
	end
end

local function stats_view(state: State): Node
	return ui.stats({
		{ label = "Blocked", value = tostring(count(state.sessions, "blocked")), tone = "error" },
		{ label = "Working", value = tostring(count(state.sessions, "working")), tone = "success" },
		{ label = "Idle", value = tostring(count(state.sessions, "idle")) },
	})
end

-- Blocked, working and idle counts as marks and numbers, short enough to
-- share the compact header's line with the tabs; the words are its tooltip.
local function counts_view(sessions: { Session }): Node
	local spans: { Span | string } = {}
	local words: { string } = {}
	for _, status in { "blocked", "working", "idle" } :: { Status } do
		local n = count(sessions, status)
		table.insert(spans, ui.span(MARK[status] .. " " .. n .. "  ", TONE[status]))
		table.insert(words, n .. " " .. status)
	end
	local node = ui.text(spans)
	local p: { [string]: any } = node.p or {}
	p.title = table.concat(words, " · ")
	node.p = p
	return node
end

-- The plan's usage, from the file `usage.sh` keeps: a line in the dock, a
-- mark and percentage per rate limit window that has not reset yet, soonest
-- reset first, and the time to the first reset. Read at most every 5 s.
local USAGE_FILE = ROOT .. "/usage.json"
local USAGE_LABEL: { [string]: string } = { five_hour = "5h", seven_day = "week" }
local usage_read = -math.huge
local usage_windows: { { label: string, pct: number, resets_at: number } } = {}

local function usage_label(key: string): string
	local known = USAGE_LABEL[key]
	if known then
		return known
	end
	local model = string.match(key, "^seven_day_(.+)$")
	return if model then "week " .. string.gsub(model, "_", " ") else (string.gsub(key, "_", " "))
end

local function usage_now(): { { label: string, pct: number, resets_at: number } }
	if tern.now() - usage_read >= 5000 then
		usage_read = tern.now()
		usage_windows = {}
		local ok, data = pcall(function()
			return tern.json.decode(tern.fs.read(USAGE_FILE, 16 * 1024))
		end)
		if ok and type(data) == "table" and type(data.windows) == "table" then
			for key, w in data.windows do
				if type(w) ~= "table" then
					continue
				end
				local pct, resets_at = tonumber(w.used_percentage), tonumber(w.resets_at)
				if pct and resets_at then
					table.insert(usage_windows, { label = usage_label(key), pct = pct, resets_at = resets_at })
				end
			end
			table.sort(usage_windows, function(a, b)
				return a.resets_at < b.resets_at
			end)
		end
	end
	-- A window that has reset since the file was written is not shown.
	local now = os.time()
	local live = {}
	for _, w in usage_windows do
		if w.resets_at > now then
			table.insert(live, w)
		end
	end
	return live
end

local function usage_view(narrow: boolean): Node?
	local windows = usage_now()
	if #windows == 0 then
		return nil
	end
	local spans: { Span | string } = { ui.span("Usage  ", "muted") }
	for i, w in windows do
		local tone = if w.pct >= 95 then "error" elseif w.pct >= 80 then "warning" else nil
		if i > 1 then
			table.insert(spans, ui.span(if narrow then " " else "  ·  ", "dim"))
		end
		table.insert(spans, ui.span(w.label .. " ", "muted"))
		table.insert(spans, ui.span(string.format("%d%%", math.floor(w.pct)), tone))
	end
	local mins = math.max(1, math.floor((windows[1].resets_at - os.time()) / 60 + 0.5))
	local left = if mins >= 1440
		then string.format("%dd %dh", mins // 1440, (mins % 1440) // 60)
		elseif mins >= 60 then string.format("%dh %02dm", mins // 60, mins % 60)
		else mins .. "m"
	table.insert(spans, ui.span(if narrow then "  ↻" .. left else "  resets in " .. left, "dim"))
	return ui.text(spans)
end

-- The narrow view's sessions: a list of a fixed height that scrolls itself
-- and keeps the selected row in view, so the header and dock never move.
-- List rows are about a third taller than the pane's cells; the header and
-- dock take about four cells (five with the usage line).
--
-- Classic, a status mark, name and time per row. In the herdr layout, laid
-- out like herdr's agent list: a header row per project (role
-- `cs.group`, which the window half's sheet draws as a quiet label nobody
-- can select), then its sessions, each a Claude mark, its title, how long
-- it has been in its status, and a ring for the status (roles
-- `cs.blocked`, `cs.working`, `cs.idle`). The keys move between sessions
-- only, so a header is never selected.
local LIST_ID = "main.sessions."
local function list_view(state: State): Node
	local herdr = herdr_layout()
	local items: { Item } = {}
	-- Per list row: its session, or false for a project's header.
	local rows: { Session | false } = {}
	local group: string? = nil
	for _, s in state.sessions do
		if not herdr then
			-- Classic: a status mark, the name (strong unless idle), the age.
			table.insert(items, {
				label = {
					ui.span(MARK[s.status] .. "  ", TONE[s.status]),
					ui.span(s.title, if s.status == "idle" then nil else "strong"),
				},
				value = { ui.span(age(s.since), "muted num") },
			})
			table.insert(rows, s)
			continue
		end
		if s.group ~= group then
			group = s.group
			table.insert(items, { label = { ui.span(s.group, "muted") } })
			table.insert(rows, false)
		end
		table.insert(items, {
			icon = "sparkle",
			label = { ui.span(s.title) },
			value = { ui.span(age(s.since), "muted num") },
		})
		table.insert(rows, s)
	end
	local list = ui.list(items)
	local kids = list.c or {}
	for i, s in rows do
		local p: { [string]: any } = kids[i].p or {}
		if s then
			p.key = s.id
			-- The window half's herdr sheet draws rows with these roles.
			p.role = if herdr then "cs." .. s.status else nil
			p.title = s.status .. " · " .. tilde(s.cwd)
		else
			p.key = "group-" .. i
			p.role = "cs.group"
		end
		kids[i].p = p
	end
	local p: { [string]: any } = list.p or {}
	p.key = "sessions"
	p.selected = if state.cursor then LIST_ID .. state.cursor else nil
	p.empty = { ui.span("No Claude Code sessions yet.", "muted") }
	-- The usage line makes the dock one row taller.
	local dock = if #usage_now() > 0 then 5 else 4
	p.max = { lines = math.max(3, math.floor((state.cx.rows - dock) * 0.72)) }
	list.p = p
	return list
end

-- The session column hides last, then the status; project and model go first.
local function table_view(state: State): Node
	local rows: { TableRow } = {}
	for _, s in state.sessions do
		table.insert(rows, {
			id = s.id,
			cells = {
				{ text = s.status, dot = TONE[s.status] },
				{ ui.span(s.title, if s.status == "idle" then nil else "strong") },
				{ ui.span(s.project, "muted") },
				{ ui.span(s.model or "", "accent") },
				{ ui.span(age(s.since), "muted num") },
			},
			title = tilde(s.cwd),
		})
	end
	local cols: { Col } = {
		{ id = "status", head = "Status", priority = 1 },
		{ id = "title", head = "Session", grow = 1, priority = 2 },
		{ id = "project", head = "Project", priority = -1 },
		{ id = "model", head = "Model", priority = -2 },
		{ id = "since", head = "For", align = "end" },
	}
	local node = ui.table(cols, rows, {
		selectable = true,
		selected = state.cursor,
		empty = "No Claude Code sessions yet. Sessions show here once the hooks in the README are installed.",
	})
	local p: { [string]: any } = node.p or {}
	p.key = "sessions"
	node.p = p
	return node
end

local function card_view(s: Session, cols: number): Node
	-- The prompt and reply take one line each: the card's border and padding
	-- take about six cells.
	local width = math.max(20, cols - 6)
	local where: { Span | string } = { ui.path(s.cwd) }
	if s.pane then
		table.insert(where, ui.span("  ·  pane " .. s.pane, "muted"))
	else
		table.insert(where, ui.span("  ·  outside Tern", "muted"))
	end
	local children: { Node } = {
		ui.kv({
			{ "Directory", where },
			{ "Status", { ui.span(s.status, TONE[s.status]), ui.span("  since " .. os.date("%H:%M:%S", s.since), "muted") } },
			{ "Last event", ui.span(s.event, "mono") },
		}),
	}
	if s.prompt then
		table.insert(children, ui.text({ ui.span("You: ", "muted"), ui.span(one_line(s.prompt, math.max(15, width - 5))) }))
	end
	if s.reply then
		table.insert(children, ui.text(one_line(s.reply, width)))
	end
	if s.doing then
		local tone = if s.status == "blocked" then "error" else "muted"
		table.insert(children, ui.text({ ui.span(if s.status == "blocked" then "Waiting: " else "Doing: ", tone), ui.span(s.doing, tone) }))
	end
	return ui.card(s.title, children, { meta = s.project .. (if s.model then "  ·  " .. s.model else "") })
end

-- Active | History, as a segmented strip of buttons; `extra` (the compact
-- header's counts) follows them on the same line.
local function tabs_view(state: State, extra: Node?): Node
	local function tab(label: string, view: View): Node
		return ui.button(label, {
			variant = "quiet",
			size = "sm",
			on = state.view == view,
			actions = { click = "view_" .. view },
		})
	end
	local parts: { Node } = { tab("Active", "active"), tab("History", "history") }
	if extra then
		table.insert(parts, extra)
	end
	return ui.row(parts)
end

-- Recent sessions, one section per project (a disclosure group, so a project
-- can fold). Every section's table has the same columns, each of them filled
-- in every row, so their edges line up from one project to the next: no
-- column starts empty and collapses, the session always comes first, and a
-- running session says so where the time would go. A row's id is its
-- session id.
local function history_view(state: State): Node
	if #history.flat == 0 then
		if history.loading then
			return ui.progress(nil, "Reading saved sessions…")
		end
		return ui.text(ui.span(history.problem or "No saved Claude Code sessions.", "muted"))
	end
	local cols: { Col } = {
		{ id = "title", head = "Session", grow = 1 },
		{ id = "branch", head = "Branch", align = "end", priority = -1, truncate = "middle" },
		{ id = "when", head = "Last used", align = "end" },
	}
	local parts: { Node } = {}
	for _, g in history.groups do
		-- Two sessions of one name in a project read apart by their prompt.
		local seen: { [string]: number } = {}
		for _, h in g.items do
			seen[h.title] = (seen[h.title] or 0) + 1
		end
		local rows: { TableRow } = {}
		for _, h in g.items do
			local s = live(h.id)
			local title: { Span | string } = { ui.span(h.title, if s then "strong" else nil) }
			if seen[h.title] > 1 and h.prompt and h.prompt ~= h.title then
				table.insert(title, ui.span("  " .. one_line(h.prompt, 50), "muted"))
			end
			local branch = h.branch or "—"
			if h.worktree then
				branch = h.worktree .. " · " .. branch
			end
			table.insert(rows, {
				id = h.id,
				cells = {
					title,
					{ ui.span(branch, "muted") },
					if s then { ui.span(s.status, TONE[s.status]) } else { ui.span(age(h.mtime), "muted num") },
				},
				title = tilde(h.cwd) .. (if h.prompt then "\n" .. one_line(h.prompt, 200) else ""),
			})
		end
		local node = ui.table(cols, rows, { selectable = true, selected = state.hcursor })
		local p: { [string]: any } = node.p or {}
		p.key = "h_" .. string.gsub(g.root, "[^%w]", "_")
		node.p = p
		table.insert(parts, ui.section({ ui.span(g.label, "strong"), ui.span("  " .. tilde(g.root), "muted") }, { node }))
	end
	local h = history.flat[hindex_of(state)]
	if h and h.prompt then
		local width = math.max(20, state.cx.cols - 6)
		table.insert(parts, ui.text({ ui.span("Last: ", "muted"), ui.span(one_line(h.prompt, math.max(15, width - 6))) }))
	end
	return ui.col(parts)
end

local function dock_view(state: State): Node
	local lines: { Node } = {}
	local usage = usage_view(state.cx.cols < COMPACT_COLS)
	if usage then
		table.insert(lines, usage)
	end
	local warn = if state.view == "history" then history.problem else problem
	if warn then
		table.insert(lines, ui.text(ui.span(warn, "warning")))
	end
	if state.view == "history" then
		local status: { Span | string } = {
			ui.span(#history.flat .. " recent sessions", "strong"),
		}
		if history.loading then
			table.insert(status, ui.span("  reading…", "muted"))
		elseif history.scanned then
			table.insert(status, ui.span("  read " .. os.date("%H:%M", history.scanned), "muted"))
		end
		table.insert(lines, ui.text(status))
		-- Narrow, the keys keep to one short line rather than wrap.
		local keys = if state.cx.cols < COMPACT_COLS
			then "⇥ active  ⏎ resume  r refresh"
			else "⇥ active  ↑↓ move  ⏎ resume in a new tab  r refresh"
		if history.more then
			keys ..= "  m more"
		end
		table.insert(lines, ui.text(ui.span(keys, "dim")))
	else
		local keys = if state.cx.cols < COMPACT_COLS
			then "⇥ history  ⏎ focus  l layout  r refresh"
			else "⇥ history  ↑↓ move  ⏎ focus pane  l layout  r refresh"
		table.insert(lines, ui.text(ui.span(keys, "dim")))
	end
	return ui.col({ ui.lines(lines) })
end

tern.block.define("sessions", {
	init =function(cx: BlockCx, _args: { string }, saved: any): State
		local previous = running[cx.pane]
		if previous then
			retire(previous)
		end
		local state: State = {
			cx = cx,
			view = if type(saved) == "table" and saved.view == "history" then "history" else "active",
			sessions = {},
			cursor = nil,
			hcursor = nil,
			window = nil,
			pending = nil,
		}
		running[cx.pane] = state
		sync(state)
		if state.view == "history" then
			show_history(state)
		end
		return state
	end,

	-- Remembers the size in cells, so the window half floats it back at that
	-- size after moving it to another tab. A resize just after a move is the
	-- layout fitting it into its new pane (a narrow column squeezes it), not
	-- yours, so it doesn't replace the size you chose.
	resize = function(_state: State, cols: number, rows: number, _cx: BlockCx)
		-- Every resize, moves included: the window half waits on this to stop
		-- changing before showing a block it hid while it settled.
		pcall(tern.fs.write, SHAPE_FILE, tern.json.encode({ cols = cols, rows = rows, at = tern.now() }))
		local ok, data = pcall(function()
			return tern.json.decode(tern.fs.read(MOVED_FILE, 4096))
		end)
		local at = if ok and type(data) == "table" then tonumber(data.at) else nil
		if at and os.time() - at <= MOVE_SETTLE_S then
			return
		end
		pcall(tern.fs.write, SIZE_FILE, tern.json.encode({ cols = cols, rows = rows }))
	end,

	save = function(state: State): any
		return { view = state.view }
	end,

	title = function(state: State): string?
		local blocked = count(state.sessions, "blocked")
		if blocked > 0 then
			return "Claude Sessions (" .. blocked .. " blocked)"
		end
		return "Claude Sessions"
	end,

	view = function(state: State, cx: BlockCx): BlockView
		if state.view == "history" then
			if state.hcursor == nil or hindex_of(state) == 0 then
				state.hcursor = if history.flat[1] then history.flat[1].id else nil
			end
			return { main = ui.col({ tabs_view(state), history_view(state) }), dock = dock_view(state) }
		end
		local narrow = cx.cols < COMPACT_COLS
		local parts: { Node } = if narrow
			then { tabs_view(state, counts_view(state.sessions)), list_view(state) }
			else { tabs_view(state), stats_view(state), table_view(state) }
		local s = state.sessions[index_of(state)]
		if s and cx.rows >= CARD_ROWS then
			table.insert(parts, card_view(s, cx.cols))
		end
		return { main = ui.col(parts), dock = dock_view(state) }
	end,

	key = function(state: State, key: Key, cx: BlockCx): boolean?
		if key.ctrl or key.alt or key.meta then
			return false
		end
		local i = if state.view == "history" then hindex_of(state) else index_of(state)
		local n = if state.view == "history" then #history.flat else #state.sessions
		local k = key.text or key.name
		if key.name == "tab" then
			if state.view == "history" then
				state.view = "active"
			else
				show_history(state)
			end
			cx:save()
		elseif k == "1" then
			state.view = "active"
			cx:save()
		elseif k == "2" then
			show_history(state)
			cx:save()
		elseif k == "m" and state.view == "history" then
			if history.more then
				history.limit += PAGE
				load_history()
			end
		elseif key.name == "up" or k == "k" then
			move(state, i - 1)
		elseif key.name == "down" or k == "j" then
			move(state, i + 1)
		elseif key.name == "home" or k == "g" then
			move(state, 1)
		elseif key.name == "end" or k == "G" then
			move(state, n)
		elseif key.name == "enter" or k == "o" then
			activate(state, cx)
		elseif k == "l" and state.view == "active" then
			pcall(tern.kv.set, "layout", if herdr_layout() then "classic" else "herdr")
			reload()
			sync(state)
		elseif k == "r" then
			if state.view == "history" then
				load_history()
			else
				reload()
				sync(state)
			end
		else
			return false
		end
		return true
	end,

	event = function(state: State, ev: UiEvent, cx: BlockCx)
		if ev.window then
			state.window = ev.window
		end
		if ev.ev == "action" and ev.act == "view_active" then
			state.view = "active"
			cx:save()
		elseif ev.ev == "action" and ev.act == "view_history" then
			show_history(state)
			cx:save()
		elseif (ev.ev == "select" or ev.ev == "activate") and type(ev.item) == "string" then
			-- Row ids are session ids; take the last segment in case the
			-- table's path prefixes them.
			local id = string.match(ev.item, "([^.]+)$")
			if state.view == "history" then
				state.hcursor = id
			elseif id and live(id) then
				state.cursor = id
			else
				-- A project's header in the list: nothing to select.
				return
			end
			if ev.ev == "activate" then
				activate(state, cx)
			end
		end
	end,
})

-- The widget renders here, where the sessions are, and reaches every window
-- attached to this host. Tern builds whose host half has no widgets get it
-- from the window half instead, through WIDGET_FILE.
if HOST_WIDGETS then
	tern.chrome.widget("sessions", {
		name = "Claude sessions",
		description = "How many Claude Code sessions are blocked or working; click to show them",
		icon = "sparkle",
		render = function(_pane: StatusPaneInfo?): WidgetView?
			return widget_view()
		end,
	})
end

load_cache()
reload()
write_panel()
tern.timer(POLL_MS, tick)

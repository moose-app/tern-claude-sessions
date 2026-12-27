--!strict
-- The window half: a palette command, a key bind and the widget's click that
-- show the sessions block floating over the current tab, wherever you are,
-- and park it again when it is already in front of you. In follow mode the
-- floating block moves to each tab you switch to, staying a picture in
-- picture, in the corner you last dragged it to.

local KIND = "claude-sessions.sessions"
-- The float's share of the tab: width, height.
local SIZE = { 0.45, 0.6 }
local CORNERS: { [string]: boolean } = { tl = true, tr = true, bl = true, br = true }

-- Follow mode (on unless turned off) and the corner, kept across reloads.
local function following(): boolean
	return tern.kv.get("follow") ~= false
end

-- The size to float it at: the cells it last had (the host half records
-- them on every resize), else a share of the tab. Values above 1 are cells.
local SIZE_FILE = tern.plugin.data .. "/size.json"
local function size(): { number }
	local ok, data = pcall(function()
		return tern.json.decode(tern.fs.read(SIZE_FILE, 4096))
	end)
	if ok and type(data) == "table" then
		local cols, rows = tonumber(data.cols), tonumber(data.rows)
		if cols and rows and cols > 1 and rows > 1 then
			return { cols, rows }
		end
	end
	return SIZE
end

local function corner(): Corner
	local c = tern.kv.get("corner")
	return if type(c) == "string" and CORNERS[c] then c :: Corner else "tr"
end

-- This block's sections and tables without their rules: the line down a
-- section's body and the line under each table cell. Other blocks keep them.
tern.css(
	"no-rules",
	[[
[data-surface="plugin.claude-sessions.sessions"] .sf-section-body {
	box-shadow: none;
}
[data-surface="plugin.claude-sessions.sessions"] .sf-tbl-c {
	box-shadow: none;
}
]]
)

-- The narrow list, laid out like herdr's agent list: quiet project headers,
-- then rounded rows of a Claude mark, the title, the age and a status ring
-- (hollow when idle, turning while it works, filled red when blocked). The
-- host half gives the rows these roles. The mark is herdr's Claude Code
-- icon (LobeHub, MIT).
tern.css(
	"herdr-look",
	[[
[data-surface="plugin.claude-sessions.sessions"] .sf-list .sf-item {
	border-radius: 8px;
	&[data-role='cs.group'] {
		min-height: 0;
		padding-top: 12px;
		padding-bottom: 4px;
		font-size: 0.92em;
		background: none;
		box-shadow: none;
		pointer-events: none;
		cursor: default;
	}
	&[data-role='cs.group']:first-child {
		padding-top: 2px;
	}
	&:is([data-role='cs.blocked'], [data-role='cs.working'], [data-role='cs.idle']) {
		gap: 10px;
		.sf-item-ic {
			background: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'%3E%3Cpath fill='%23D97757' fill-rule='evenodd' d='M20.998 10.949H24v3.102h-3v3.028h-1.487V20H18v-2.921h-1.487V20H15v-2.921H9V20H7.488v-2.921H6V20H4.487v-2.921H3V14.05H0V10.95h3V5h17.998v5.949zM6 10.949h1.488V8.102H6v2.847zm10.51 0H18V8.102h-1.49v2.847z'/%3E%3C/svg%3E") center / 16px no-repeat;
		}
		.sf-item-ic .ico {
			display: none;
		}
		.sf-item-label {
			flex: 1 1 auto;
		}
		.sf-item-value {
			display: inline-flex;
			align-items: center;
			gap: 12px;
		}
		.sf-item-value::after {
			content: '';
			flex: none;
			box-sizing: border-box;
			width: 10px;
			height: 10px;
			border-radius: 50%;
			border: 1.5px solid var(--t3);
		}
	}
	&[data-role='cs.working'] .sf-item-value::after {
		width: 12px;
		height: 12px;
		border: 2px solid color-mix(in srgb, var(--sf-c-warning, #c98a2b) 25%, transparent);
		border-top-color: var(--sf-c-warning, #c98a2b);
		border-right-color: var(--sf-c-warning, #c98a2b);
		animation: cs-spin 1s linear infinite;
	}
	&[data-role='cs.blocked'] .sf-item-value::after {
		border-color: var(--sf-c-error, #d0493f);
		background: var(--sf-c-error, #d0493f);
		animation: cs-pulse 1.6s ease-in-out infinite;
	}
	&.sel,
	&.sel:hover {
		background-color: var(--l2);
		box-shadow: none;
	}
}
@keyframes cs-spin {
	to {
		transform: rotate(360deg);
	}
}
@keyframes cs-pulse {
	50% {
		opacity: 0.35;
	}
}
@media (prefers-reduced-motion: reduce) {
	[data-surface="plugin.claude-sessions.sessions"] .sf-item-value::after {
		animation: none !important;
	}
}
]]
)

-- Floats lean in 3D by default; keep them flat rectangles. This applies to
-- every float in the window, not only this block.
tern.css(
	"flat-floats",
	[[
.tn-stage {
	--pip-tilt-x: 0deg;
	--pip-tilt-y: 0deg;
	--pip-lean: 0deg;
}
]]
)

local function find(cx: WindowCx): PaneInfo?
	-- By block kind alone: a Claude Code session can be titled "Claude
	-- Sessions…" too, and must never be moved or parked as the panel.
	for _, pane in cx.session:panes() do
		if pane.block == KIND then
			return pane
		end
	end
	return nil
end

-- The tiled pane holding corner `c` of a tab: a float over it sits in the
-- tab's own corner, and it is clamped to that pane, not to whichever column
-- had focus. At a side-by-side split, a right corner takes the right part;
-- at a stacked one, a bottom corner takes the lower part. `skip` (the block
-- itself, while it is still a split) is never the answer: a block can't
-- float over itself, so its sibling takes the corner instead.
local function corner_leaf(tree: TabTree?, c: Corner, skip: number?): number?
	if tree == nil then
		return nil
	elseif tree.pane then
		return if tree.pane == skip then nil else tree.pane
	end
	local second = if tree.split == "right" then (c == "tr" or c == "br") else (c == "bl" or c == "br")
	local near = if second then tree[2] else tree[1]
	local far = if second then tree[1] else tree[2]
	return corner_leaf(near, c, skip) or corner_leaf(far, c, skip)
end

-- When this half last moved the block, so the host half can tell a clamp
-- (the layout fitting it into a smaller pane) from a resize of yours.
local MOVED_FILE = tern.plugin.data .. "/moved.json"
local function moved()
	pcall(tern.fs.write, MOVED_FILE, tern.json.encode({ at = os.time() }))
end

-- Where the floating block was last seen: closing that tab takes it along,
-- and `rescue` opens it again in the tab you land on.
local home: { pane: number, tab: number }? = nil

local function remember(cx: WindowCx)
	local found = find(cx)
	local tab = if found and found.floating and not found.parked then cx.session:tab_of(found.pane) else nil
	home = if found and tab then { pane = found.pane, tab = tab } else nil
end

-- A block floated straight from a split settles in the bottom right
-- whatever corner the float asked for. Tern's own "Move picture in picture
-- to …" action moves the focused picture in picture, so a moment after each
-- float, if it sits in another corner, focus it, run that action and give
-- focus back.
local CORNER_ACTION: { [string]: string } = {
	tl = "pip_corner:top_left",
	tr = "pip_corner:top_right",
	bl = "pip_corner:bottom_left",
	br = "pip_corner:bottom_right",
}

local function corner_of(cx: WindowCx, pane: number): Corner?
	local tab = cx.session:tab_of(pane)
	local layout = if tab then cx.session:layout(tab) else nil
	for _, f in (if layout then layout.floats else {}) do
		if f.pane == pane then
			return f.corner
		end
	end
	return nil
end

-- Hides the block's whole pane while it settles (it opens as a split, then
-- floats and moves to its corner) and shows it once it is in place, as CSS
-- `visibility` does. The pane is the one holding this block's surface; a
-- `.tn-pane` rule reaches its frame, header and shadow too. The stylesheet
-- is replaced, not toggled, and a timer always shows the block again.
local SHOW_AFTER_MS = 1500
local hidden_until = 0

local function hide(on: boolean)
	tern.css(
		"settling",
		if on
			then [[
.tn-pane:has([data-surface="plugin.claude-sessions.sessions"]) {
	visibility: hidden;
}
]]
			else ""
	)
end

-- Each hide starts a settle with its own number; only the wait that settle
-- started shows the block again, so another check landing meanwhile (a
-- focus event, the half-second tick) can't show it early.
local settling = 0

local function hide_while_settling(): number
	settling += 1
	local mine = settling
	hidden_until = tern.now() + SHOW_AFTER_MS
	hide(true)
	tern.timer(SHOW_AFTER_MS + 50, function()
		if settling == mine and tern.now() >= hidden_until then
			hidden_until = 0
			hide(false)
		end
	end)
	return mine
end

-- Shows the block, when `mine` is the settle in progress (nil: any).
local function show_settled(mine: number?)
	if hidden_until > 0 and (mine == nil or mine == settling) then
		hidden_until = 0
		hide(false)
	end
end

-- Shows the block once it has its resting size and has stopped moving:
-- after it floats, Tern first gives it a larger size, then the one asked
-- for, and flies it to its corner meanwhile; the view changes layout as it
-- narrows. Its cells reach the resting size before the flight ends, so a
-- matching size alone is not enough. The window half can't read a pane's
-- size, so the host half records every resize in SHAPE_FILE.
--
-- It shows after the size has held for SETTLE_MS (the flight takes about
-- 250 ms), whether or not it matches the size asked for (a smaller pane
-- squeezes it), and by SHOW_AFTER_MS at the latest.
local SHAPE_FILE = tern.plugin.data .. "/shape.json"
local TICK_MS = 40
local SETTLE_MS = 320

local function show_when_steady(mine: number, pane: number, last: string?, still: number, waited: number)
	tern.timer(TICK_MS, function(cx: WindowCx?)
		if mine ~= settling then
			-- A newer settle took over.
			return
		end
		if cx == nil or cx.session:pane(pane) == nil or waited >= SHOW_AFTER_MS then
			show_settled(mine)
			return
		end
		local ok, text = pcall(tern.fs.read, SHAPE_FILE, 4096)
		local now = if ok then text else nil
		still = if now == last then still + TICK_MS else 0
		if still >= SETTLE_MS then
			show_settled(mine)
		else
			show_when_steady(mine, pane, now, still, waited + TICK_MS)
		end
	end)
end

-- Puts a floating block in corner `c`. `mine`, the settle it belongs to,
-- shows the block when it rests; without one (a block already on screen)
-- there is nothing to show.
local function keep_corner(pane: number, c: Corner, tries: number, mine: number?)
	tern.timer(80, function(cx: WindowCx?)
		if cx == nil then
			show_settled(mine)
			return
		end
		local now = corner_of(cx, pane)
		if now == nil or now == c or tries < 1 then
			if mine and mine == settling and hidden_until > 0 then
				show_when_steady(mine, pane, nil, 0, 0)
			end
			return
		end
		local back = cx.session:focused()
		cx.layout:focus(pane)
		local ok = pcall(function()
			cx.actions:run(CORNER_ACTION[c])
		end)
		if back and back ~= pane then
			cx.layout:focus(back)
		end
		-- Check again: the action may land a frame later. The last check shows
		-- the block whether or not it moved.
		keep_corner(pane, c, if ok then tries - 1 else 0, mine)
	end)
end

local function float(cx: WindowCx, pane: number, focus: boolean?): (boolean, string?)
	local c = corner()
	local tab = cx.session:tab_of(pane)
	local layout = if tab then cx.session:layout(tab) else nil
	moved()
	local ok, err = cx.layout:float(
		pane,
		if layout then corner_leaf(layout.root, c, pane) else nil,
		c,
		{ focus = focus ~= false, size = size() }
	)
	if ok then
		if focus ~= false then
			cx.layout:focus(pane)
		end
		-- A block hidden while it settles is shown once it rests in its corner.
		keep_corner(pane, c, 2, if hidden_until > 0 then settling else nil)
	end
	remember(cx)
	return ok, err
end

-- Floats a block that was just opened while Tern closes a tab: right then,
-- its new tab's layout isn't settled and the float is refused, so try on
-- later ticks until it floats. Short ticks keep the split it opens as on
-- screen briefly; after the last try (about a second) it stays a split.
local FLOAT_TRIES = 30
local FLOAT_TICK_MS = 30
local function float_soon(pane: number, tries: number)
	tern.timer(FLOAT_TICK_MS, function(cx: WindowCx?)
		if cx == nil then
			return
		end
		local info = cx.session:pane(pane)
		if info == nil or info.floating then
			remember(cx)
			return
		end
		local ok, err = float(cx, pane, false)
		if ok then
			return
		elseif tries > 1 then
			float_soon(pane, tries - 1)
		else
			show_settled()
			cx:toast("error", "Claude Sessions reopened, but could not float", err)
		end
	end)
end

-- Opens a new block beside the focused pane and floats it: at once when you
-- open it, in a moment when it reopens after its tab closed. Nil when the
-- host half isn't loaded.
local function open_new(cx: WindowCx, focus: boolean): number?
	if not focus then
		-- Installed before the block opens, so its first frame is hidden too.
		hide_while_settling()
	end
	local pane = cx:new_block(KIND, nil, "beside", { focus = focus })
	if pane == nil then
		show_settled()
		return nil
	end
	if focus then
		local ok, err = float(cx, pane, true)
		if not ok then
			cx:toast("error", "Claude Sessions opened, but could not float", err)
		end
	else
		-- Reopening after its tab closed: it shows as a split first, so keep
		-- it out of sight until it floats in its corner.
		float_soon(pane, FLOAT_TRIES)
	end
	return pane
end

-- Moves a floating block to the tab you are in, still floating: one float
-- call over a pane there moves it without docking it on the way. A parked
-- or docked block stays where it is; so does one already in this tab.
local function follow(ev: FocusEvent, cx: WindowCx)
	if not following() then
		return
	end
	local found = find(cx)
	if found == nil or found.pane == ev.pane or found.parked or not found.floating then
		return
	end
	if cx.session:tab_of(found.pane) == ev.tab then
		return
	end
	local c = corner()
	local layout = cx.session:layout(ev.tab)
	local over = if layout then corner_leaf(layout.root, c) else nil
	if over == nil then
		return
	end
	moved()
	local ok, err = cx.layout:float(found.pane, over, c, { focus = false, size = size() })
	if ok then
		keep_corner(found.pane, c, 2)
	elseif err then
		cx:toast("error", "Claude Sessions could not follow you to this tab", err)
	end
end

-- Whether the block floated at the last look: Tern's own Picture in picture
-- action (⌃⌘P, the pane menu) floats it in the bottom right whatever corner
-- was saved, so a block that starts floating is put in its corner.
local was_floating = false

local function settle(cx: WindowCx)
	local found = find(cx)
	local now = found ~= nil and found.floating == true and not found.parked
	if found and now and not was_floating then
		keep_corner(found.pane, corner(), 2)
	end
	was_floating = now
end

-- Tern's own Picture in picture (⌃⌘P, the pane menu) floats the focused
-- pane in the bottom right at a size of its own, then the block settles. Run
-- first: when it is this block's split about to float, hide it, let the
-- built-in float it, then put it in its corner and show it when it rests.
-- Every other pane, and a block already floating (⌃⌘P docks it), is left
-- to the built-in alone.
pcall(tern.override, "pip", function(cx: WindowCx): boolean?
	local found = find(cx)
	if found == nil or found.pane ~= cx.session:focused() or found.floating or found.parked then
		return nil
	end
	local mine = hide_while_settling()
	local pane = found.pane
	-- Marked floating now, so the half-second check doesn't start a second
	-- corner fix of its own (which would show the block without waiting).
	was_floating = true
	tern.timer(0, function(after: WindowCx?)
		local info = if after then after.session:pane(pane) else nil
		if info and info.floating then
			keep_corner(pane, corner(), 2, mine)
		else
			was_floating = false
			show_settled(mine)
		end
	end)
	return nil
end)

tern.on("focus", function(ev: FocusEvent, cx: WindowCx)
	follow(ev, cx)
	remember(cx)
	settle(cx)
end)

-- Closing the tab the block floats in closes it too; in follow mode it opens
-- again, floating in the tab you land on, without taking focus. Closing the
-- block itself (its tab stays) puts it away for good, as before.
local function rescue(cx: WindowCx)
	local was = home
	home = nil
	if was == nil or not following() or find(cx) ~= nil then
		return
	end
	if cx.session:layout(was.tab) ~= nil then
		-- Its tab is still here: the block was closed on purpose.
		return
	end
	if cx.session:focused() == nil then
		-- No tab left to land on (the session ended): leave it closed.
		return
	end
	open_new(cx, false)
end

-- A reload need not emit window_start; the first focus event fills it in then.
tern.on("window_start", remember)

tern.on("tab_closed", function(ev: TabEvent, cx: WindowCx)
	if home and home.tab == ev.tab then
		rescue(cx)
	end
end)

-- The block's own pane closing may come before its tab's `tab_closed`, while
-- the tab still shows in the layout: decide a moment later, when it has gone
-- or not.
tern.on("pane_closed", function(ev: PaneEvent, _cx: WindowCx)
	if home and home.pane == ev.pane then
		tern.timer(250, function(cx: WindowCx?)
			if cx and home and home.pane == ev.pane then
				rescue(cx)
			end
		end)
	end
end)

-- A drag lets it go in a corner: remember it for the next move. Docking it by
-- dragging into the split tree makes it a split again, so the next time it
-- floats, it is put in that corner.
tern.on("float_moved", function(ev: FloatMovedEvent, cx: WindowCx)
	local found = find(cx)
	if found and ev.pane == found.pane then
		if ev.corner and not ev.docked then
			tern.kv.set("corner", ev.corner)
		end
		was_floating = ev.docked == nil
	end
end)

tern.command({
	id = "follow",
	title = "Toggle Claude sessions following tabs",
	icon = "sparkle",
	run = function(cx: WindowCx)
		local on = not following()
		tern.kv.set("follow", on)
		cx:toast(
			"info",
			if on then "Claude Sessions follows you between tabs" else "Claude Sessions stays in its tab",
			if on then "The floating panel moves to each tab you switch to." else nil
		)
	end,
})

-- The list's layout, kept in the store both halves read: "classic" (status
-- first, every session) unless set to "herdr" (Tern panes only, by where they
-- are, a header per project). The block shows the change at its next read.
tern.command({
	id = "layout",
	title = "Toggle Claude sessions herdr layout",
	icon = "sparkle",
	run = function(cx: WindowCx)
		local herdr = tern.kv.get("layout") ~= "herdr"
		tern.kv.set("layout", if herdr then "herdr" else "classic")
		cx:toast(
			"info",
			if herdr then "Claude Sessions: herdr layout" else "Claude Sessions: classic layout",
			if herdr
				then "Sessions in open Tern panes, by where they are, grouped by project."
				else "Every session, blocked first, then working, then idle."
		)
	end,
})

local function toggle(cx: WindowCx)
	local focused = cx.session:focused()
	local here = if focused then cx.session:tab_of(focused) else nil
	local found = find(cx)
	if found == nil then
		if open_new(cx, true) == nil then
			cx:toast("error", "Claude Sessions is not loaded on this host", "Install the plugin where your panes run.")
		end
		return
	end
	local pane = found.pane
	if pane == focused then
		-- In front of you: put it away, still running, for the next toggle.
		cx.layout:park(pane)
		home = nil
	elseif found.parked then
		cx.layout:unpark(pane)
		float(cx, pane)
	elseif here and cx.session:tab_of(pane) ~= here then
		cx.layout:move_to_tab(pane, here)
		float(cx, pane)
	else
		cx.layout:focus(pane)
	end
end

tern.command({
	id = "open",
	title = "Show Claude sessions",
	icon = "sparkle",
	run = toggle,
})

tern.bind("alt+shift+cmd+c", "plugin.claude-sessions.open")

-- The widget bar's button (place it with palette › Edit widgets…) renders
-- in the host half, which refreshes it when the counts change. The host also
-- writes what it shows to WIDGET_FILE, read here every two seconds for the
-- status segment, and for a widget of this half's where the host half has
-- none (Tern 0.9.13): a window half's widget of the same id would win over
-- the host's, so this half offers one only then.
local WIDGET_FILE = tern.plugin.data .. "/widget.json"
local raw: string? = nil
local view: WidgetView? = nil
local window_widget = false

local function offer_widget(host_has_one: boolean)
	local want = not host_has_one and tern.chrome.widget ~= nil
	if want == window_widget then
		return
	end
	window_widget = want
	tern.chrome.widget("sessions", if want
		then {
			name = "Claude sessions",
			description = "How many Claude Code sessions are blocked or working; click to show them",
			icon = "sparkle",
			render = function(_pane: StatusPaneInfo?): WidgetView?
				return view
			end,
		}
		else nil)
end

-- Which terminal panes report work in progress, for the host half: a turn
-- stopped with Esc fires no hook, so a session it thinks is working, in a
-- pane that has gone quiet, is idle. Written only when it changes.
local BUSY_FILE = tern.plugin.data .. "/busy.json"
local busy_written: string? = nil

local function write_busy(cx: WindowCx)
	local panes: { string } = {}
	for _, p in cx.session:panes() do
		if (p.kind == "terminal" or p.kind == "agent") and p.busy ~= nil then
			table.insert(panes, string.format('"%d":%s', p.pane, if p.busy then "true" else "false"))
		end
	end
	table.sort(panes)
	local text = "{" .. table.concat(panes, ",") .. "}"
	if text ~= busy_written then
		busy_written = text
		pcall(tern.fs.write, BUSY_FILE, text)
	end
end

-- Where each pane sits, for the host half to list sessions in that order, as
-- herdr does: counting through the Tern sessions, each one's tabs in order,
-- and each tab's panes left to right and top to bottom (its floats after
-- them). Written only when it changes.
local ORDER_FILE = tern.plugin.data .. "/order.json"
local order_written: string? = nil

local function write_order(cx: WindowCx)
	local session_rank: { [number]: number } = {}
	for i, s in cx.session:sessions() do
		session_rank[s.id] = i
	end
	local tabs = cx.session:tabs()
	table.sort(tabs, function(a: TabInfo, b: TabInfo): boolean
		local ra, rb = session_rank[a.session] or math.huge, session_rank[b.session] or math.huge
		if ra ~= rb then
			return ra < rb
		end
		return a.position < b.position
	end)
	local parts: { string } = {}
	local function place(pane: number)
		table.insert(parts, string.format('"%d":%d', pane, #parts + 1))
	end
	local function walk(tree: TabTree?)
		if tree == nil then
			return
		elseif tree.pane then
			place(tree.pane)
			return
		end
		walk(tree[1])
		walk(tree[2])
	end
	for _, tab in tabs do
		local layout = cx.session:layout(tab.id)
		if layout then
			walk(layout.root)
			for _, f in layout.floats do
				place(f.pane)
			end
		end
	end
	local text = "{" .. table.concat(parts, ",") .. "}"
	if text ~= order_written then
		order_written = text
		pcall(tern.fs.write, ORDER_FILE, text)
	end
end

-- Plan usage alerts. `usage.sh`, the Claude Code status line command, keeps
-- the rate limit windows of your plan in USAGE_FILE; a toast says so when a
-- window first reaches each of the thresholds (80, 95 and 100 percent unless
-- `usage_thresholds` in the plugin's kv.json lists others), once per window:
-- what has been announced is kept in `usage_alerts` until the window resets.
-- getenv is guarded: this half's API isn't known to have it, and a throw at
-- load would take every window feature down with it.
local function env(name: string): string?
	local ok, value = pcall(function()
		return tern.getenv(name)
	end)
	return if ok and type(value) == "string" then value else nil
end
local USAGE_FILE = (env("CLAUDE_TERN_SESSIONS") or ((env("HOME") or "") .. "/.claude/tern-sessions")) .. "/usage.json"
local DEFAULT_THRESHOLDS = { 80, 95, 100 }
local WINDOW_NAMES: { [string]: string } = {
	five_hour = "5-hour",
	seven_day = "weekly",
}

type UsageWindow = { key: string, name: string, pct: number, resets_at: number }

local function window_name(key: string): string
	local known = WINDOW_NAMES[key]
	if known then
		return known
	end
	local model = string.match(key, "^seven_day_(.+)$")
	if model then
		return "weekly " .. string.gsub(model, "_", " ")
	end
	return (string.gsub(key, "_", " "))
end

-- The windows in the file that haven't reset yet, by name.
local function read_usage(): { UsageWindow }
	local out: { UsageWindow } = {}
	local ok, data = pcall(function()
		return tern.json.decode(tern.fs.read(USAGE_FILE, 16 * 1024))
	end)
	if not ok or type(data) ~= "table" or type(data.windows) ~= "table" then
		return out
	end
	local now = os.time()
	for key, w in data.windows do
		if type(w) ~= "table" then
			continue
		end
		local pct, resets_at = tonumber(w.used_percentage), tonumber(w.resets_at)
		-- A window that has reset since the file was written shows its old
		-- number until the next status line update.
		-- pct - pct is 0 only for a finite number: inf and NaN stay out.
		if pct and pct - pct == 0 and resets_at and resets_at > now then
			table.insert(out, { key = key, name = window_name(key), pct = pct, resets_at = resets_at })
		end
	end
	table.sort(out, function(a: UsageWindow, b: UsageWindow): boolean
		return a.resets_at < b.resets_at
	end)
	return out
end

local function thresholds(): { number }
	local set = tern.kv.get("usage_thresholds")
	local list: { number } = {}
	if type(set) == "table" then
		for _, v in set do
			if type(v) == "number" and v > 0 then
				table.insert(list, v)
			end
		end
	end
	if #list == 0 then
		list = table.clone(DEFAULT_THRESHOLDS)
	end
	table.sort(list)
	return list
end

local function in_words(secs: number): string
	local mins = math.max(1, math.floor(secs / 60 + 0.5))
	if mins >= 1440 then
		return string.format("%dd %dh", mins // 1440, (mins % 1440) // 60)
	elseif mins >= 60 then
		return string.format("%dh %02dm", mins // 60, mins % 60)
	end
	return string.format("%dm", mins)
end

-- One toast's text for all of them: a new toast replaces the last.
local function describe(windows: { UsageWindow }): (string, string)
	local first = windows[1]
	if #windows == 1 then
		return string.format("Claude %s usage at %d%%", first.name, math.floor(first.pct)),
			"Resets in " .. in_words(first.resets_at - os.time())
	end
	local used: { string } = {}
	local resets: { string } = {}
	for _, w in windows do
		table.insert(used, string.format("%s %d%%", w.name, math.floor(w.pct)))
		table.insert(resets, w.name .. " in " .. in_words(w.resets_at - os.time()))
	end
	return "Claude usage: " .. table.concat(used, " · "), "Resets: " .. table.concat(resets, ", ")
end

local function check_usage(cx: WindowCx)
	-- While muted the levels are still kept, so turning the alerts back on
	-- doesn't announce thresholds that were crossed in the meantime.
	local muted = tern.kv.get("usage_alerts_off") == true
	local limits = thresholds()
	local seen = tern.kv.get("usage_alerts")
	local alerts: { [string]: { resets_at: number, level: number } } = if type(seen) == "table" then seen else {}
	local changed = false
	local windows = read_usage()
	-- Forget a window once it has reset. One the file merely doesn't list now
	-- (a status line update with fewer windows) keeps its state, or it would
	-- be announced again when it comes back.
	local present: { [string]: boolean } = {}
	for _, w in windows do
		present[w.key] = true
	end
	for key in alerts do
		if not present[key] and alerts[key].resets_at <= os.time() then
			alerts[key] = nil
			changed = true
		end
	end
	local crossed: { UsageWindow } = {}
	local worst = 0
	for _, w in windows do
		local level = 0
		for _, t in limits do
			if w.pct >= t then
				level = t
			end
		end
		local last = alerts[w.key]
		-- Another reset time, by more than the jitter in how it is reported,
		-- is a new window: its alerts start over.
		if last == nil or math.abs(last.resets_at - w.resets_at) > 600 then
			last = { resets_at = w.resets_at, level = 0 }
			alerts[w.key] = last
			changed = true
		end
		if level > last.level then
			last.level = level
			last.resets_at = w.resets_at
			changed = true
			table.insert(crossed, w)
			worst = math.max(worst, level)
		end
	end
	if #crossed > 0 and not muted then
		local text, sub = describe(crossed)
		cx:toast(if worst >= 95 then "error" else "info", text, sub)
	end
	if changed then
		tern.kv.set("usage_alerts", alerts)
	end
end

tern.command({
	id = "usage",
	title = "Show Claude plan usage",
	icon = "sparkle",
	run = function(cx: WindowCx)
		local windows = read_usage()
		if #windows == 0 then
			cx:toast(
				"info",
				"No Claude plan usage yet",
				"It appears after a Claude Code reply, once usage.sh is the status line command."
			)
			return
		end
		local text, sub = describe(windows)
		cx:toast("info", text, sub)
	end,
})

tern.command({
	id = "usage-alerts",
	title = "Toggle Claude plan usage alerts",
	icon = "sparkle",
	run = function(cx: WindowCx)
		local on = tern.kv.get("usage_alerts_off") == true
		tern.kv.set("usage_alerts_off", if on then false else true)
		cx:toast(
			"info",
			if on then "Claude plan usage alerts on" else "Claude plan usage alerts off",
			if on then "You are told when a window reaches 80%, 95% and 100%." else nil
		)
	end,
})

-- The plan's usage is a segment of its own: "5h 2% · week 4%", yellow from
-- 80% and red from 95%, and a click shows where each window stands.
local SHORT_NAMES: { [string]: string } = { five_hour = "5h", seven_day = "week" }

local function usage_segment(): StatusSegment?
	local windows = read_usage()
	if #windows == 0 then
		return nil
	end
	local parts: { string } = {}
	local top = 0
	for _, w in windows do
		top = math.max(top, w.pct)
		local label = SHORT_NAMES[w.key]
		if label == nil then
			-- Per-model windows (seven_day_opus) would crowd the bar, but
			-- they still set its colour.
			continue
		end
		table.insert(parts, string.format("%s %d%%", label, math.floor(w.pct)))
	end
	if #parts == 0 then
		return nil
	end
	return {
		text = table.concat(parts, " · "),
		icon = "sparkle",
		tone = if top >= 95 then "error" elseif top >= 80 then "warning" else "muted",
		command = "plugin.claude-sessions.usage",
	}
end

-- The session list docked under the file tree, off unless turned on. Tern has
-- no slot there, so this floats an overlay over the tree's foot and pads the
-- tree to make room. Both lean on Tern's own class names. Side tabs move the
-- tree off the left edge, so dock.css hides the panel there.
local PANEL_FILE = tern.plugin.data .. "/panel.json"
-- Tern's window state, for the tree's width.
local STATE_FILE = tern.plugin.data .. "/../../state.json"
local MAX_ROWS = 8
-- Heights dock.css gives each part, to size the panel.
local ROW_PX, HEAD_PX, MORE_PX = 28, 26, 22
local docked: string? = nil

local function read_json(path: string): any
	local ok, data = pcall(function()
		return tern.json.decode(tern.fs.read(path, 256 * 1024))
	end)
	return if ok and type(data) == "table" then data else nil
end

local function undock()
	if docked then
		docked = nil
		tern.ui.unmount("dock")
		tern.css("dock", "")
	end
end

local function dock(cx: WindowCx?)
	if tern.kv.get("dock") ~= true then
		undock()
		return
	end
	local data = read_json(PANEL_FILE)
	local readable = data ~= nil and type(data.rows) == "table"
	-- Half written: keep what is shown. Nothing shown yet: show no sessions.
	if not readable and docked then
		return
	end
	local all: { any } = if readable then data.rows else {}
	local state = read_json(STATE_FILE)
	local tree = if state and type(state.file_tree) == "table" then state.file_tree else {}
	local focused = if cx then cx.session:focused() else nil
	local blocked, working = 0, 0
	local rows: { any } = {}
	for _, row in all do
		blocked += if row.status == "blocked" then 1 else 0
		working += if row.status == "working" then 1 else 0
	end
	-- The cap never hides a blocked row behind others (herdr orders by place).
	local urgent = math.min(blocked, MAX_ROWS)
	local spare = MAX_ROWS - urgent
	for _, row in all do
		local is_blocked = row.status == "blocked"
		if (if is_blocked then urgent else spare) > 0 then
			if is_blocked then
				urgent -= 1
			else
				spare -= 1
			end
			row.current = row.pane ~= nil and row.pane == focused
			table.insert(rows, row)
		end
	end
	local model = { rows = rows, more = #all - #rows, blocked = blocked, working = working }
	-- 8px above, 8px below and the 1px rule.
	local height = 17 + HEAD_PX + math.max(1, #rows) * ROW_PX
	height += if model.more > 0 then MORE_PX else 0
	local width = tonumber(tree.width) or 254
	local key = tern.json.encode(model) .. width
	if key == docked then
		return
	end
	if docked then
		tern.ui.update("dock", model)
	else
		tern.ui.mount("dock", {
			ui = "dock",
			slot = "overlay.panel",
			model = model,
			event = function(ev, cx: WindowCx)
				local pane = tonumber(string.match(ev.key, "^pane(%d+)$"))
				if ev.ev == "click" and pane then
					local found = cx.session:pane(pane)
					cx.layout:focus(pane)
					if found == nil then
						cx:toast("info", "That session's pane is not in this window")
					end
				end
			end,
			closed = function()
				docked = nil
				tern.css("dock", "")
			end,
		})
	end
	-- After the mount, so a failed one leaves no gap in the tree.
	tern.css("dock", string.format(":root { --cs-dock-w: %dpx; --cs-dock-h: %dpx; }\n:root:not(.tabs-v) nav.ft { padding-bottom: %dpx; }", width, height, height))
	docked = key
end

tern.command({
	id = "dock",
	title = "Toggle Claude sessions under the file tree",
	icon = "sparkle",
	run = function(cx: WindowCx)
		local on = tern.kv.get("dock") ~= true
		tern.kv.set("dock", on)
		dock(cx)
		cx:toast("info", if on then "Claude Sessions docked under the file tree" else "Claude Sessions undocked")
	end,
})

-- Every 500 ms: whether the block just started floating (a menu action
-- floats it without a focus event); every fourth tick, the widget's file
-- and which panes are busy.
local ticks = 0
local usage_shown = ""
local function poll(cx: WindowCx?)
	ticks += 1
	if ticks % 4 == 1 then
		local ok, text = pcall(tern.fs.read, WIDGET_FILE, 64 * 1024)
		if ok and text ~= raw then
			raw = text
			local decoded, data = pcall(tern.json.decode, text)
			if decoded and type(data) == "table" then
				offer_widget(data.host_widget == true)
				data.host_widget = nil
				view = data
			else
				view = nil
			end
			tern.chrome.refresh()
		end
		if cx then
			write_busy(cx)
			pcall(write_order, cx)
		end
	end
	-- Every 10 seconds, the plan's usage.
	if cx and ticks % 20 == 1 then
		pcall(check_usage, cx)
	end
	-- The status segment only re-reads when the bar is refreshed: every 30 seconds.
	if ticks % 60 == 1 then
		-- Under pcall, like check_usage: an error here must not end the poll
		-- loop, which reschedules itself below.
		pcall(function()
			local seg = usage_segment()
			local shown = if seg then seg.text .. "|" .. tostring(seg.tone) else ""
			if shown ~= usage_shown then
				usage_shown = shown
				tern.chrome.refresh()
			end
		end)
	end
	if cx then
		settle(cx)
	end
	pcall(dock, cx)
	tern.timer(500, poll)
end

-- The same summary as a segment of the widget bar's Plugin segments widget,
-- whichever pane has focus: Tern builds without plugin widgets have these.
tern.chrome.status(function(_pane: StatusPaneInfo): { StatusSegment }?
	local segments: { StatusSegment } = {}
	local v = view
	if v ~= nil then
		table.insert(segments, { text = v.text, icon = "sparkle", tone = v.tone, command = v.command })
	end
	local ok, usage = pcall(usage_segment)
	if ok and usage then
		table.insert(segments, usage)
	end
	return if #segments > 0 then segments else nil
end)

poll()

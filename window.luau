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
	for _, pane in cx.session:panes() do
		if pane.block == KIND or string.sub(pane.title, 1, #"Claude Sessions") == "Claude Sessions" then
			return pane
		end
	end
	return nil
end

local function float(cx: WindowCx, pane: number)
	local c = corner()
	local tab = cx.session:tab_of(pane)
	local layout = if tab then cx.session:layout(tab) else nil
	moved()
	cx.layout:float(pane, if layout then corner_leaf(layout.root, c) else nil, c, { focus = true, size = size() })
	cx.layout:focus(pane)
end

-- The tiled pane holding corner `c` of a tab: a float over it sits in the
-- tab's own corner, and it is clamped to that pane, not to whichever column
-- had focus. At a side-by-side split, a right corner takes the right part;
-- at a stacked one, a bottom corner takes the lower part.
local function corner_leaf(tree: TabTree?, c: Corner): number?
	if tree == nil then
		return nil
	elseif tree.pane then
		return tree.pane
	end
	local second = if tree.split == "right" then (c == "tr" or c == "br") else (c == "bl" or c == "br")
	local child = if second then tree[2] else tree[1]
	return corner_leaf(child or tree[1], c)
end

-- When this half last moved the block, so the host half can tell a clamp
-- (the layout fitting it into a smaller pane) from a resize of yours.
local MOVED_FILE = tern.plugin.data .. "/moved.json"
local function moved()
	pcall(tern.fs.write, MOVED_FILE, tern.json.encode({ at = os.time() }))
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
	if not ok and err then
		cx:toast("error", "Claude Sessions could not follow you to this tab", err)
	end
end

tern.on("focus", follow)

-- A drag lets it go in a corner: remember it for the next move.
tern.on("float_moved", function(ev: FloatMovedEvent, cx: WindowCx)
	local found = find(cx)
	if found and ev.pane == found.pane and ev.corner then
		tern.kv.set("corner", ev.corner)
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

local function toggle(cx: WindowCx)
	local focused = cx.session:focused()
	local here = if focused then cx.session:tab_of(focused) else nil
	local found = find(cx)
	if found == nil then
		local pane = cx:new_block(KIND, nil, "beside", { focus = true })
		if pane == nil then
			cx:toast("error", "Claude Sessions is not loaded on this host", "Install the plugin where your panes run.")
			return
		end
		float(cx, pane)
		return
	end
	local pane = found.pane
	if pane == focused then
		-- In front of you: put it away, still running, for the next toggle.
		cx.layout:park(pane)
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

-- The widget bar's button: the host half writes what it shows whenever the
-- counts change; this half reads it every two seconds. Place it with
-- palette › Edit widgets….
local WIDGET_FILE = tern.plugin.data .. "/widget.json"
local raw: string? = nil
local view: WidgetView? = nil

local function poll()
	local ok, text = pcall(tern.fs.read, WIDGET_FILE, 64 * 1024)
	if ok and text ~= raw then
		raw = text
		local decoded, data = pcall(tern.json.decode, text)
		view = if decoded and type(data) == "table" then data else nil
		tern.chrome.refresh()
	end
	tern.timer(2000, poll)
end

-- The same summary as a segment of the widget bar's Plugin segments widget,
-- whichever pane has focus: Tern builds without plugin widgets have these.
tern.chrome.status(function(_pane: StatusPaneInfo): { StatusSegment }?
	local v = view
	if v == nil then
		return nil
	end
	return { { text = v.text, icon = "sparkle", tone = v.tone, command = v.command } }
end)

if tern.chrome.widget then
	tern.chrome.widget("sessions", {
		name = "Claude sessions",
		description = "How many Claude Code sessions are blocked or working; click to show them",
		icon = "sparkle",
		render = function(_pane: StatusPaneInfo?): WidgetView?
			return view
		end,
	})
end

poll()

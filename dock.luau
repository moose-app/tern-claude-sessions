-- The session list under the file tree: one row a session, click to focus.
local function draw(ui, model)
	ui.el("list", "", "div")
	local function add(key, parent, tag, class, text)
		ui.el(key, parent, tag)
		ui.classes(key, class)
		if text then
			ui.text(key, text)
		end
	end
	add("head", "list", "div", "head")
	add("name", "head", "span", "name", "Claude Sessions")
	if model.blocked > 0 then
		add("blocked", "head", "span", "count blocked", model.blocked .. " blocked")
	end
	if model.working > 0 then
		add("working", "head", "span", "count", model.working .. " working")
	end
	for i, row in model.rows do
		local key = if row.pane then "pane" .. row.pane else "row" .. i
		add(key, "list", "div", "row " .. row.status .. (if row.current then " current" else "")
			.. (if row.pane then "" else " outside"))
		ui.attr(key, "title", row.title .. "\n" .. row.project .. " · " .. row.status)
		add(key .. "-dot", key, "span", "dot")
		add(key .. "-title", key, "span", "title", row.title)
		add(key .. "-age", key, "span", "age", row.age)
		if row.pane then
			ui.bind(key, "click")
		end
	end
	if #model.rows == 0 then
		add("none", "list", "div", "empty", "No sessions")
	end
	if model.more > 0 then
		add("more", "list", "div", "more", "+" .. model.more .. " more")
	end
end

return {
	mount = draw,
	update = function(ui, model)
		ui.remove("list")
		draw(ui, model)
	end,
}

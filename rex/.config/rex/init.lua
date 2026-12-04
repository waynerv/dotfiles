-- Match tmux/.config/tmux/tmux.conf and herdr/.config/herdr/config.toml
-- where Rex has an equivalent action.
-- https://www.superlogical.com/rex/docs/customize/key-sequences
local prefix = "ctrl+space>"

local function prefix_bind(key, action, args)
	rex.bind(prefix .. key, action, args)
end

local directions = {
	h = "left",
	j = "down",
	k = "up",
	l = "right",
}

-- Session
prefix_bind("shift+n", "session.new")
prefix_bind("shift+x", "session.close")
prefix_bind("g", "session.switch")

-- Tab
prefix_bind("c", "client.tab.new")
prefix_bind(",", "client.tab.rename")
prefix_bind("shift+7", "client.tab.close") -- & on a US layout

local function active_window_id(session_id)
	-- An empty window query resolves the active tab without loading every pane's layout.
	local matches = assert(rex.call("target.resolve", {
		scope = { session = session_id },
		kinds = { "window" },
		queries = { "" },
	}))
	return assert(matches.results[1].target, "No active tab").window_id
end

local function select_tab(ctx, session_id, window_id)
	if ctx.server then
		-- Session IDs and client connections are scoped to the host that owns the tab.
		local attached = assert(rex.call("session.attach", { session_id = session_id }))
		assert(rex.call("client.perform", {
			client_id = attached.client_id,
			action = "session.select",
			args = { session_id = session_id, window_id = window_id or attached.view.active_window_id },
		}))
	else
		rex.client.queue("session.select", {
			session_id = session_id,
			window_id = window_id or active_window_id(session_id),
		})
	end
end

-- Use the session API to wrap within the current session's tabs only.
for key, direction in pairs({ n = "next", p = "previous" }) do
	local name = "tab_" .. direction .. "_in_session"
	local method = "focus_" .. direction .. "_window"
	rex.action({
		name = name,
		title = "Switch tab in current session: " .. direction,
		run = function(ctx)
			local session_id = assert(ctx.session_id, "No current session")
			assert(rex.session[method]({ session_id = session_id, wrap = true }))
			select_tab(ctx, session_id)
		end,
	})
	prefix_bind(key, name)
	prefix_bind("ctrl+" .. key, name)
end
rex.action({
	name = "tab_goto_in_session",
	title = "Go to tab in current session",
	args = { index = "integer" },
	run = function(ctx, args)
		local session_id = assert(ctx.session_id, "No current session")
		local view = assert(rex.session.view({ session_id = session_id }))
		local tab = view.windows[args.index]
		if tab then
			select_tab(ctx, session_id, tab.window_id)
		end
	end,
})
for index = 1, 9 do
	prefix_bind(tostring(index), "tab_goto_in_session", { index = index })
end

-- Pane
prefix_bind("shift+5", "pane.split", { direction = "right" })
prefix_bind("shift+'", "pane.split", { direction = "down" })
prefix_bind("z", "pane.zoom")
prefix_bind("x", "pane.close")
-- h/j/k/l focus panes, Alt moves them, and Shift resizes them.
for key, direction in pairs(directions) do
	prefix_bind(key, "pane.focus", { direction = direction })
	prefix_bind("ctrl+" .. key, "pane.focus", { direction = direction })
	prefix_bind("alt+" .. key, "pane.move", { direction = direction })
	prefix_bind("shift+" .. key, "pane.resize", { direction = direction, amount = 5 })
end
-- Press the prefix twice to send Ctrl+Space to the terminal.
prefix_bind("ctrl+space", "pane.send_key", { key = "ctrl+space" })

prefix_bind("r", "client.config.reload")
prefix_bind("b", "client.sidebar.toggle")

-- Last focused session & tab
local function focus_recent(ctx, filter)
	local target = assert(rex.call("focus_history.reverse", filter))
	if target.reversed then
		-- The server moved focus; show that tab in the invoking client too.
		select_tab(ctx, target.session_id, target.window_id)
	end
end

rex.action({
	name = "last_session",
	title = "Switch to last session",
	run = function(ctx)
		focus_recent(ctx, { not_session_id = assert(ctx.session_id, "No current session") })
	end,
})
prefix_bind("shift+s", "last_session")

rex.action({
	name = "last_tab_in_session",
	title = "Switch to last tab in current session",
	run = function(ctx)
		local session_id = assert(ctx.session_id, "No current session")
		focus_recent(ctx, { session_id = session_id, not_window_id = active_window_id(session_id) })
	end,
})
prefix_bind("space", "last_tab_in_session")

-- tabs mode
rex.mode("tabs", { exclusive = true })
prefix_bind("w", "client.mode.enter", { name = "tabs" })
rex.bind("tabs/j", "client.tab.next")
rex.bind("tabs/k", "client.tab.previous")
rex.bind("tabs/enter", "client.mode.exit")

-- resize mode
-- Use this mode for repeated resizing without re-entering the prefix.
-- h/j/k/l and arrows resize; Shift takes larger steps.
-- Escape, Enter, or q leaves the mode.
rex.mode("resize", { exclusive = true })
prefix_bind("shift+r", "client.mode.enter", { name = "resize" })
for key, direction in pairs(directions) do
	for _, resize_key in ipairs({ key, direction }) do
		rex.bind("resize/" .. resize_key, "pane.resize", { direction = direction })
		rex.bind("resize/shift+" .. resize_key, "pane.resize", { direction = direction, amount = 15 })
	end
end
rex.bind("resize/=", "pane.balance")
rex.bind("resize/enter", "client.mode.exit")
rex.bind("resize/q", "client.mode.exit")

-- Git actions in the command palette.
local function git(cwd, ...)
	local result = assert(rex.exec({ "git", ... }, { cwd = cwd, text = false }))
	assert(result.ok, result.stderr)
	return result.stdout
end

local function git_prompt(prompt, options)
	local value, reason, detail = prompt(options)
	if value == nil and reason ~= "cancelled" then
		error(detail or reason, 0)
	end
	return value
end

local function git_root(ctx)
	-- rex.exec runs on the config host, even if the pane belongs to another server.
	assert(not ctx.server, "Run this action on the Rex host that owns the repository")
	local process = assert(rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id }))
	local cwd = assert(process.foreground and process.foreground.cwd, "Cannot determine the pane's working directory")
	return (git(cwd, "rev-parse", "--show-toplevel"):gsub("\n$", ""))
end

local function prompt_branch(ctx)
	local root = git_root(ctx)
	local basename = root:match("([^/]+)/?$") or root
	local branch = git_prompt(rex.ui.input, { title = "New branch in " .. basename, placeholder = "feature/my-change" })
	if branch then
		assert(git(root, "check-ref-format", "--branch", branch) == branch .. "\n", "Enter a literal branch name")
	end
	return root, branch
end

rex.action({
	name = "new_branch",
	title = "Git: Create and Switch to Branch…",
	run = function(ctx)
		local root, branch = prompt_branch(ctx)
		if branch then
			git(root, "switch", "-c", branch)
		end
	end,
})

rex.action({
	name = "new_worktree",
	title = "Git: Create Worktree with New Branch…",
	run = function(ctx)
		local root, branch = prompt_branch(ctx)
		if not branch then
			return
		end
		local path = git_prompt(rex.ui.input, {
			title = "Worktree directory for " .. branch,
			value = root .. "-" .. branch:gsub("/", "-"),
			confirm = "Create worktree",
		})
		if not path then
			return
		end
		assert(path ~= "", "Enter a worktree directory")
		-- Git's worktree add -b can leave a branch behind if the directory is unusable.
		git(root, "worktree", "add", "--detach", "--", path, "HEAD")
		local ok, err = pcall(git, root, "-C", path, "switch", "-c", branch)
		if not ok then
			if git(root, "-C", path, "branch", "--show-current") == "" then
				git(root, "worktree", "remove", "--", path)
			end
			error(err, 0)
		end
	end,
})

rex.action({
	name = "remove_worktree",
	title = "Git: Remove Worktree…",
	run = function(ctx)
		local root = git_root(ctx)
		local listing = git(root, "worktree", "list", "--porcelain", "-z")
		local main = listing:match("^worktree ([^%z]+)") -- Git lists the main worktree first.
		local items = {}
		for record in listing:gmatch("(.-%z)%z") do
			local path = record:match("^worktree ([^%z]+)")
			local unavailable = record:find("%zlocked[ %z]") or record:find("%zprunable[ %z]")
			if path ~= main and path ~= root and not unavailable then
				local branch = record:match("%zbranch refs/heads/([^%z]+)")
				table.insert(items, { id = path, title = branch or "Detached HEAD", subtitle = path })
			end
		end
		if #items == 0 then
			local basename = root:match("([^/]+)/?$") or root
			error("No worktrees available to remove in " .. basename .. ".", 0)
		end
		local path = git_prompt(rex.ui.pick, {
			title = "Remove worktree",
			placeholder = "Filter worktrees",
			confirm = "Remove worktree",
			items = items,
		})
		if path then
			git(root, "worktree", "remove", "--", path)
		end
	end,
})

rex.bind("ctrl+cmd+b", "new_branch")
rex.bind("ctrl+cmd+w", "new_worktree")
rex.bind("ctrl+cmd+r", "remove_worktree")

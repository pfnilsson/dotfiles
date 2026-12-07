require("remark").setup({
	-- "run" creates the pending review directly instead of copying a gh command
	github = { mode = "run", open = true },
})

-- Send the review to the sidekick Claude window. Passed as `text` rather than
-- `msg` so sidekick doesn't expand `{...}` templates inside code snippets.
require("remark").register_exporter("sidekick", function(review)
	if #review.comments == 0 then
		return vim.notify("remark: no comments to send", vim.log.levels.WARN)
	end
	local lines = require("remark.exporters.text").lines(review)
	local text = vim.tbl_map(function(line)
		return { { line } }
	end, lines)
	require("sidekick.cli").send({ name = "claude", text = text, focus = true })
end)

---------------------------------------------------------------------------
-- PR review state
--
-- Kept in a file inside the worktree's own git dir, so every worktree has its
-- own review and it survives restarting nvim. Remark's comments themselves
-- only live in memory, so export before quitting.
---------------------------------------------------------------------------

local function notify(msg, level)
	vim.notify(msg, level, { title = "Review" })
end

---@return boolean ok, string out
local function git(args)
	local out = vim.system(vim.list_extend({ "git" }, args), { text = true }):wait()
	local ok = out.code == 0
	return ok, vim.trim(ok and out.stdout or (out.stderr ~= "" and out.stderr or out.stdout))
end

-- async command, callback runs on the main loop
local function run(cmd, cb)
	vim.system(cmd, { text = true }, vim.schedule_wrap(cb))
end

local function state_path()
	local ok, dir = git({ "rev-parse", "--absolute-git-dir" })
	return ok and (dir .. "/remark-review.json") or nil
end

local function read_state()
	local path = state_path()
	if not path or vim.fn.filereadable(path) == 0 then
		return nil
	end
	local ok, state = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), "\n"))
	return ok and state or nil
end

local function write_state(state)
	local path = state_path()
	if path then
		vim.fn.writefile({ vim.json.encode(state) }, path)
	end
end

local function clear_state()
	local path = state_path()
	if path then
		os.remove(path)
	end
end

-- point gitsigns at the merge-base, so signs and hunks match the PR diff
local applied_base = nil
local function apply_base(state)
	local ok, mb = git({ "merge-base", "HEAD", state.base })
	require("gitsigns").change_base(ok and mb or state.base, true)
	applied_base = state.base
end

local function reset_base()
	require("gitsigns").reset_base(true)
	applied_base = nil
end

local function stash_ref(message)
	local _, list = git({ "stash", "list", "--format=%gd%x09%s" })
	for line in list:gmatch("[^\n]+") do
		local ref, subject = line:match("^(%S+)\t(.*)$")
		if subject and subject:find(message, 1, true) then
			return ref
		end
	end
end

-- remark asks before discarding comments, which would pop up over the hunk
-- picker, so starting a review refuses while old comments are still around
local function has_leftovers()
	local ok, session = pcall(require, "remark.session")
	local count = ok and #session.all() or 0
	if count > 0 then
		notify(("%d comment(s) left from the last review, send or clear them first"):format(count), vim.log.levels.WARN)
	end
	return count > 0
end

local function confirm(prompt, yes, fn)
	vim.ui.select({ yes, "Cancel" }, { prompt = prompt }, function(choice)
		if choice == yes then
			fn()
		end
	end)
end

---------------------------------------------------------------------------
-- Combined steps
---------------------------------------------------------------------------

local function start_pr_review(pr)
	if read_state() then
		return notify("already reviewing a PR here, finish it first", vim.log.levels.WARN)
	end
	if has_leftovers() then
		return
	end

	local function checkout(stashed)
		local _, branch = git({ "branch", "--show-current" })
		local _, head = git({ "rev-parse", "HEAD" })
		local state = {
			pr = pr.number,
			return_to = branch ~= "" and branch or head,
			detached = branch == "",
			stash = stashed,
		}
		local function fail(what, out)
			local ref = stashed and stash_ref(stashed)
			if ref then
				git({ "stash", "pop", ref })
			end
			notify(what .. " failed:\n" .. (out.stderr or ""), vim.log.levels.ERROR)
		end

		-- Fetch GitHub's pull/N/head ref straight into a local branch instead of
		-- `gh pr checkout`: that needs the PR branch in origin's fetch refspec,
		-- which single-branch monorepo clones don't have. Works for forks too.
		local pr_branch = ("review/%d"):format(pr.number)
		notify(("checking out #%d..."):format(pr.number))
		run({ "git", "fetch", "origin", ("+refs/pull/%d/head:refs/heads/%s"):format(pr.number, pr_branch) }, function(out)
			if out.code ~= 0 then
				return fail("fetching the PR", out)
			end
			-- lets `gh pr view` (and remark's GitHub export) find the PR from this branch
			git({ "config", ("branch.%s.remote"):format(pr_branch), "origin" })
			git({ "config", ("branch.%s.merge"):format(pr_branch), ("refs/pull/%d/head"):format(pr.number) })
			-- mark it, so cleanup only ever offers branches made for reviews
			git({ "config", ("branch.%s.remarkReview"):format(pr_branch), "true" })
			local switched, err = git({ "switch", pr_branch })
			if not switched then
				return fail("switching to " .. pr_branch, { stderr = err })
			end
			local _, pr_head = git({ "rev-parse", "HEAD" })
			state.branch, state.head = pr_branch, pr_head
			run({ "gh", "pr", "view", tostring(pr.number), "--json", "baseRefName", "-q", ".baseRefName" }, function(view)
				local base_branch = view.code == 0 and vim.trim(view.stdout) or "main"
				state.base = "origin/" .. base_branch
				-- explicit refspec, so origin/<base> exists even if it isn't fetched normally
				local refspec = ("+refs/heads/%s:refs/remotes/origin/%s"):format(base_branch, base_branch)
				run({ "git", "fetch", "origin", refspec }, function()
					write_state(state)
					vim.cmd("checktime")
					apply_base(state)
					require("remark").start()
					notify(("reviewing #%d against %s"):format(pr.number, state.base))
					Snacks.picker.git_diff({ base = state.base })
				end)
			end)
		end)
	end

	local ok, dirty = git({ "status", "--porcelain", "--untracked-files=no" })
	if ok and dirty ~= "" then
		local message = ("remark: before reviewing PR #%d"):format(pr.number)
		confirm("You have local changes", "Stash them and continue", function()
			local stashed, err = git({ "stash", "push", "-m", message })
			if not stashed then
				return notify("git stash failed:\n" .. err, vim.log.levels.ERROR)
			end
			checkout(message)
		end)
	else
		checkout(nil)
	end
end

local function pick_pr()
	Snacks.picker.gh_pr({
		confirm = function(picker, item)
			picker:close()
			if item then
				start_pr_review(item)
			end
		end,
	})
end

local function finish_pr_review(state)
	local prompt = ("Finish reviewing #%d? Switches back to %s"):format(state.pr, state.return_to)
	confirm(prompt, "Finish", function()
		local args = state.detached and { "switch", "--detach", state.return_to } or { "switch", state.return_to }
		local ok, err = git(args)
		if not ok then
			return notify("couldn't switch back:\n" .. err, vim.log.levels.ERROR)
		end

		-- delete the review branch unless something was committed on it
		local _, tip = git({ "rev-parse", state.branch })
		if tip == state.head then
			git({ "branch", "-D", state.branch })
		else
			notify(("kept branch %s, it has local commits"):format(state.branch), vim.log.levels.WARN)
		end

		if state.stash then
			local ref = stash_ref(state.stash)
			local popped, perr = false, "couldn't find stash '" .. state.stash .. "'"
			if ref then
				popped, perr = git({ "stash", "pop", ref })
			end
			if not popped then
				notify("didn't restore your stash, run `git stash list`:\n" .. perr, vim.log.levels.WARN)
			end
		end

		clear_state()
		reset_base()
		vim.cmd("checktime")
		require("remark").clear() -- asks before discarding leftover comments
		notify(("finished reviewing #%d"):format(state.pr))
	end)
end

local function update_pr(state)
	local ok, dirty = git({ "status", "--porcelain", "--untracked-files=no" })
	if not ok or dirty ~= "" then
		return notify("commit or discard your edits on the PR branch first", vim.log.levels.WARN)
	end
	notify(("fetching #%d..."):format(state.pr))
	run({ "git", "fetch", "origin", ("refs/pull/%d/head"):format(state.pr) }, function(out)
		if out.code ~= 0 then
			return notify("fetching the PR failed:\n" .. (out.stderr or ""), vim.log.levels.ERROR)
		end
		local _, new_head = git({ "rev-parse", "FETCH_HEAD" })
		if new_head == state.head then
			return notify(("#%d is up to date"):format(state.pr))
		end
		-- the tree is clean and the branch is ours, so a hard reset also covers force-pushes
		git({ "reset", "--hard", "FETCH_HEAD" })
		state.head = new_head
		write_state(state)
		vim.cmd("checktime")
		apply_base(state)
		notify(("updated #%d to %s"):format(state.pr, new_head:sub(1, 8)))
	end)
end

local function review_local()
	if has_leftovers() then
		return
	end
	require("remark").start()
	Snacks.picker.git_diff()
end

local function cleanup_branches()
	local _, current = git({ "branch", "--show-current" })
	local _, out = git({ "config", "--get-regexp", [[^branch\..*\.remarkreview$]] })
	local items = {}
	for line in out:gmatch("[^\n]+") do
		local name = line:match("^branch%.(.+)%.remarkreview%s")
		if name and name ~= current then
			items[#items + 1] = { text = name, branch = name }
		end
	end
	if #items == 0 then
		return notify("no old review branches")
	end
	Snacks.picker.pick({
		title = "Delete review branches (<Tab> select, <C-a> all)",
		items = items,
		format = "text",
		layout = { preset = "select" },
		confirm = function(picker)
			local selected = picker:selected({ fallback = true })
			picker:close()
			local deleted = {}
			for _, item in ipairs(selected) do
				local ok, err = git({ "branch", "-D", item.branch })
				if ok then
					deleted[#deleted + 1] = item.branch
				else
					notify(err, vim.log.levels.ERROR)
				end
			end
			if #deleted > 0 then
				notify("deleted " .. table.concat(deleted, ", "))
			end
		end,
	})
end

---------------------------------------------------------------------------
-- The menu
---------------------------------------------------------------------------

local function menu()
	local state = read_state()
	-- after restarting nvim, put gitsigns back on the PR base
	if state and applied_base ~= state.base then
		apply_base(state)
	end

	local items = {}
	local function add(label, fn)
		items[#items + 1] = { label = label, fn = fn }
	end

	if state then
		add(("PR #%d: show hunks"):format(state.pr), function()
			Snacks.picker.git_diff({ base = state.base })
		end)
		add(("PR #%d: update to latest commits"):format(state.pr), function()
			update_pr(state)
		end)
		add(("PR #%d: create pending GitHub review"):format(state.pr), function()
			require("remark").export("github")
		end)
		add(("PR #%d: finish (switch back, delete branch)"):format(state.pr), function()
			finish_pr_review(state)
		end)
	else
		add("Review a PR...", pick_pr)
		add("Review local changes", review_local)
	end
	add("Send review to Claude", function()
		require("remark").export("sidekick")
	end)
	add("Copy review to clipboard", function()
		require("remark").export("clipboard")
	end)
	add("List comments", function()
		require("remark").list()
	end)
	add("View review", function()
		require("remark").view()
	end)
	add("Clear comments", function()
		require("remark").clear()
	end)
	add("Clean up old review branches", cleanup_branches)

	vim.ui.select(items, {
		prompt = state and ("Reviewing PR #%d"):format(state.pr) or "Review",
		format_item = function(item)
			return item.label
		end,
	}, function(item)
		if item then
			item.fn()
		end
	end)
end

-- Commenting stays on direct keys: it's frequent and needs the visual range.
vim.keymap.set("n", "<leader>mm", menu, { desc = "Review menu" })
vim.keymap.set({ "n", "x" }, "<leader>mc", "<cmd>RemarkComment<cr>", { desc = "Comment line/selection" })
vim.keymap.set("n", "<leader>mf", "<cmd>RemarkComment!<cr>", { desc = "Comment file" })
vim.keymap.set("n", "<leader>me", "<cmd>RemarkEdit<cr>", { desc = "Edit comment" })
vim.keymap.set("n", "<leader>mx", "<cmd>RemarkDelete<cr>", { desc = "Delete comment" })

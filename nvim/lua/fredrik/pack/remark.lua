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

-- git reads pathspecs relative to the cwd; these paths are relative to the
-- repo root, which differ when nvim was opened in a subfolder
local function top(path)
	return ":(top)" .. path
end

-- async command, callback runs on the main loop
local function run(cmd, cb)
	vim.system(cmd, { text = true }, vim.schedule_wrap(cb))
end

-- Progress for slow steps, as a native progress message: shown in the
-- command line and, in terminals that support it (Ghostty), as a busy
-- indicator. Steps are counted ("2/5") rather than given made-up percentages.
local function new_task(title, total)
	local opts = { kind = "progress", source = "review", title = title, status = "running" }
	local count = 0
	local function echo(msg)
		local ok, id = pcall(vim.api.nvim_echo, { { msg } }, false, opts)
		if ok then
			opts.id = id
		end
		vim.cmd("redraw")
	end
	return {
		-- for flows where an optional step turns up, like stashing
		set_total = function(n)
			total = n
		end,
		step = function(msg)
			count = count + 1
			local counter = (total or 1) > 1 and ("%d/%d "):format(count, total) or ""
			echo(counter .. msg .. "...")
		end,
		done = function(msg)
			opts.status = "success"
			echo(msg)
		end,
		fail = function(msg)
			opts.status = "failed"
			echo(msg)
		end,
	}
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

local function confirm(prompt, yes, fn, on_cancel)
	vim.ui.select({ yes, "Cancel" }, { prompt = prompt }, function(choice)
		if choice == yes then
			fn()
		elseif on_cancel then
			on_cancel()
		end
	end)
end

---------------------------------------------------------------------------
-- Viewed files, synced with the "Viewed" checkboxes on GitHub, so progress
-- shows in both places and GitHub resets files that change after viewing.
---------------------------------------------------------------------------

local FILES_QUERY = [[
query($id: ID!, $after: String) {
  node(id: $id) {
    ... on PullRequest {
      files(first: 100, after: $after) {
        nodes { path changeType viewerViewedState }
        pageInfo { hasNextPage endCursor }
      }
    }
  }
}]]

local MARK_MUTATION = [[
mutation($id: ID!, $path: String!) {
  %s(input: { pullRequestId: $id, path: $path }) { clientMutationId }
}]]

local ICONS = {
	VIEWED = { "✓ ", "DiagnosticOk" },
	UNVIEWED = { "○ ", "Comment" },
	DISMISSED = { "! ", "DiagnosticWarn" }, -- changed since you viewed it
}

-- { pr = N, list = { { path, change, viewed } } }, in GitHub's file order
local files_cache = nil

local function graphql(query, vars, cb)
	local cmd = { "gh", "api", "graphql", "-f", "query=" .. query }
	for k, v in pairs(vars) do
		vim.list_extend(cmd, { "-f", k .. "=" .. v })
	end
	run(cmd, function(out)
		local ok, res = pcall(vim.json.decode, out.stdout or "")
		if out.code ~= 0 or not ok or res.errors then
			local err = ok and res.errors and vim.inspect(res.errors) or out.stderr
			return cb(nil, err)
		end
		cb(res)
	end)
end

-- the PR's node id, needed by the GraphQL calls
local function with_pr_id(state, cb, on_err)
	if state.pr_id then
		return cb(state.pr_id)
	end
	run({ "gh", "pr", "view", tostring(state.pr), "--json", "id", "-q", ".id" }, function(out)
		if out.code ~= 0 then
			notify("couldn't look up the PR:\n" .. (out.stderr or ""), vim.log.levels.ERROR)
			return on_err and on_err()
		end
		state.pr_id = vim.trim(out.stdout)
		write_state(state)
		cb(state.pr_id)
	end)
end

local function fetch_files(state, cb, on_err)
	with_pr_id(state, function(id)
		local list = {}
		local function page(after)
			graphql(FILES_QUERY, { id = id, after = after }, function(res, err)
				local files = res and vim.tbl_get(res, "data", "node", "files")
				if not files then
					notify("couldn't load the PR's files:\n" .. (err or ""), vim.log.levels.ERROR)
					return on_err and on_err()
				end
				for _, f in ipairs(files.nodes) do
					local viewed = f.viewerViewedState
					list[#list + 1] = { path = f.path, change = f.changeType, viewed = viewed, confirmed = viewed }
				end
				if files.pageInfo.hasNextPage then
					return page(files.pageInfo.endCursor)
				end
				files_cache = { pr = state.pr, list = list }
				cb(list)
			end)
		end
		page(nil)
	end, on_err)
end

local function with_files(state, cb)
	if files_cache and files_cache.pr == state.pr then
		return cb(files_cache.list)
	end
	fetch_files(state, cb)
end

-- Sends a file's current viewed state to GitHub. One request per file at a
-- time; if it was toggled again meanwhile, the newer state goes out next.
local inflight = {}
local function sync_viewed(state, file, on_revert)
	if inflight[file.path] then
		return
	end
	local want = file.viewed == "VIEWED"
	inflight[file.path] = true
	local mutation = MARK_MUTATION:format(want and "markFileAsViewed" or "unmarkFileAsViewed")
	graphql(mutation, { id = state.pr_id, path = file.path }, function(res, err)
		inflight[file.path] = nil
		if not res then
			file.viewed = file.confirmed
			notify("couldn't update " .. file.path .. " on GitHub:\n" .. (err or ""), vim.log.levels.ERROR)
			return on_revert and on_revert()
		end
		file.confirmed = want and "VIEWED" or "UNVIEWED"
		if (file.viewed == "VIEWED") ~= want then
			sync_viewed(state, file, on_revert)
		end
	end)
end

-- Updates the state right away and syncs it in the background, so the UI
-- never waits on GitHub. on_revert runs if GitHub refuses.
local function set_viewed(state, file, viewed, on_revert)
	file.viewed = viewed and "VIEWED" or "UNVIEWED"
	sync_viewed(state, file, on_revert)
end

local function progress(list)
	local done = 0
	for _, f in ipairs(list) do
		if f.viewed == "VIEWED" then
			done = done + 1
		end
	end
	return done, #list
end

local function repo_root()
	local _, root = git({ "rev-parse", "--show-toplevel" })
	return root
end

-- The whole PR's diff, split per file. Loaded once per PR head, in the
-- background, comparing commits (merge-base..HEAD) so git never scans the
-- working tree: per-file diffs on every cursor move froze big monorepos.
local pr_diff = { head = nil, files = nil, waiting = {} }

local function split_diff(text)
	local starts = {}
	if text:sub(1, 11) == "diff --git " then
		starts[1] = 1
	end
	local i = 1
	while true do
		local at = text:find("\ndiff --git ", i, true)
		if not at then
			break
		end
		starts[#starts + 1] = at + 1
		i = at + 1
	end
	local files = {}
	for n, from in ipairs(starts) do
		local to = starts[n + 1] and starts[n + 1] - 2 or #text
		local chunk = text:sub(from, to)
		local path = chunk:match("^diff %-%-git [^\n]- b/([^\n]*)")
		if path then
			files[path] = chunk
		end
	end
	return files
end

local function load_pr_diff(state, cb)
	if pr_diff.head == state.head and pr_diff.files then
		return cb(pr_diff.files)
	end
	table.insert(pr_diff.waiting, cb)
	if pr_diff.head == state.head then
		return -- already loading
	end
	pr_diff.head, pr_diff.files = state.head, nil
	local head = state.head
	run({ "git", "diff", "--no-color", "--no-ext-diff", "--merge-base", state.base, "HEAD" }, function(out)
		if pr_diff.head ~= head then
			return -- the PR moved on while this ran
		end
		pr_diff.files = out.code == 0 and split_diff(out.stdout or "") or {}
		local waiting = pr_diff.waiting
		pr_diff.waiting = {}
		for _, fn in ipairs(waiting) do
			fn(pr_diff.files)
		end
	end)
end

-- first changed line on the new side of a file's diff
local function first_change(diff)
	local line
	for text in diff:gmatch("[^\n]*") do
		local start = text:match("^@@ %-%d+,?%d* %+(%d+)")
		if start then
			line = tonumber(start)
		elseif line then
			local c = text:sub(1, 1)
			if c == "+" or c == "-" then
				return math.max(line, 1)
			elseif c == " " then
				line = line + 1
			end
		end
	end
	return 1
end

-- open a PR file at its first change
local function open_file(state, file)
	if file.change == "DELETED" then
		return notify(file.path .. " is deleted in this PR, its diff is in the file list preview")
	end
	vim.cmd.edit(vim.fn.fnameescape(repo_root() .. "/" .. file.path))
	local diff = pr_diff.head == state.head and pr_diff.files and pr_diff.files[file.path]
	if not diff then
		local _
		_, diff = git({ "diff", "-U0", "--merge-base", state.base, "HEAD", "--", top(file.path) })
	end
	pcall(vim.api.nvim_win_set_cursor, 0, { first_change(diff), 0 })
end

local function files_picker(state)
	local task = new_task(("PR #%d files"):format(state.pr))
	task.step("loading the file list")
	load_pr_diff(state, function() end)
	-- always refetch, to pick up anything marked on the web
	fetch_files(state, function(list)
		task.done(("%d files"):format(#list))
		local items = {}
		for i, f in ipairs(list) do
			items[i] = { text = f.path, f = f }
		end
		local function title()
			local done, total = progress(list)
			return ("PR #%d: %d/%d viewed  (<Tab> check/uncheck)"):format(state.pr, done, total)
		end
		local function redraw(picker)
			picker.title = title()
			picker:update_titles()
			picker.list:update({ force = true })
		end
		local function toggle(picker, item, step)
			if not item then
				return
			end
			set_viewed(state, item.f, item.f.viewed ~= "VIEWED", function()
				redraw(picker)
			end)
			picker.list:move(step)
			redraw(picker)
		end
		local picker = Snacks.picker.pick({
			title = title(),
			finder = function()
				return items
			end,
			format = function(item)
				local icon = ICONS[item.f.viewed] or ICONS.UNVIEWED
				return { { icon[1], icon[2] }, { item.f.path } }
			end,
			preview = function(ctx)
				if not pr_diff.files then
					return ctx.preview:set_lines({ "loading the diff..." })
				end
				local diff = pr_diff.files[ctx.item.f.path]
				if not diff then
					return ctx.preview:set_lines({ "no diff for this file (binary?)" })
				end
				ctx.item.diff = diff
				return require("snacks.picker.preview").diff(ctx)
			end,
			confirm = function(picker, item)
				picker:close()
				if item then
					open_file(state, item.f)
				end
			end,
			actions = {
				toggle_viewed_down = function(picker, item)
					toggle(picker, item, 1)
				end,
				toggle_viewed_up = function(picker, item)
					toggle(picker, item, -1)
				end,
			},
			-- <Tab> is multi-select in other pickers, which this list has no use for
			win = {
				input = {
					keys = {
						["<Tab>"] = { "toggle_viewed_down", mode = { "n", "i" } },
						["<S-Tab>"] = { "toggle_viewed_up", mode = { "n", "i" } },
					},
				},
				list = { keys = { ["<Tab>"] = "toggle_viewed_down", ["<S-Tab>"] = "toggle_viewed_up" } },
			},
		})
		load_pr_diff(state, function()
			if picker and not picker.closed and picker.preview then
				picker.preview:show(picker, { force = true })
			end
		end)
	end, function()
		task.fail("couldn't load the file list")
	end)
end

-- Mark the current file viewed and move on to the next unviewed one, like
-- ticking "Viewed" on GitHub. On a file that's already viewed, unmarks it.
local function toggle_current_viewed()
	local state = read_state()
	if not state then
		return notify("not reviewing a PR", vim.log.levels.WARN)
	end
	local root = repo_root()
	local name = vim.api.nvim_buf_get_name(0)
	local rel = vim.fs.relpath(vim.uv.fs_realpath(root) or root, vim.uv.fs_realpath(name) or name)
	with_files(state, function(list)
		local idx
		for i, f in ipairs(list) do
			if f.path == rel then
				idx = i
				break
			end
		end
		if not idx then
			return notify(("%s isn't part of PR #%d"):format(rel or name, state.pr), vim.log.levels.WARN)
		end
		local file = list[idx]
		local viewed = file.viewed ~= "VIEWED"
		set_viewed(state, file, viewed)
		local done, total = progress(list)
		if not viewed then
			return notify(("unmarked %s (%d/%d viewed)"):format(file.path, done, total))
		end
		local deleted_left = 0
		for step = 1, #list - 1 do
			local next_file = list[(idx + step - 1) % #list + 1]
			if next_file.viewed ~= "VIEWED" then
				if next_file.change ~= "DELETED" then
					notify(("%d/%d viewed, next: %s"):format(done, total, next_file.path))
					return open_file(state, next_file)
				end
				deleted_left = deleted_left + 1
			end
		end
		if deleted_left > 0 then
			notify(("%d/%d viewed, %d deleted file(s) left, check them in the file list"):format(done, total, deleted_left))
		else
			notify(("all %d files viewed"):format(total))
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
	local task = new_task(("Review #%d"):format(pr.number), 5)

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
			task.fail(what .. " failed")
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
		task.step("fetching the PR")
		run({ "git", "fetch", "origin", ("+refs/pull/%d/head:refs/heads/%s"):format(pr.number, pr_branch) }, function(out)
			if out.code ~= 0 then
				return fail("fetching the PR", out)
			end
			-- lets `gh pr view` (and remark's GitHub export) find the PR from this branch
			git({ "config", ("branch.%s.remote"):format(pr_branch), "origin" })
			git({ "config", ("branch.%s.merge"):format(pr_branch), ("refs/pull/%d/head"):format(pr.number) })
			-- mark it, so cleanup only ever offers branches made for reviews
			git({ "config", ("branch.%s.remarkReview"):format(pr_branch), "true" })
			task.step("switching to " .. pr_branch)
			run({ "git", "switch", pr_branch }, function(switched)
				if switched.code ~= 0 then
					return fail("switching to " .. pr_branch, switched)
				end
				local _, pr_head = git({ "rev-parse", "HEAD" })
				state.branch, state.head = pr_branch, pr_head
				task.step("looking up the PR")
				run({ "gh", "pr", "view", tostring(pr.number), "--json", "baseRefName,id" }, function(view)
					local ok, info = pcall(vim.json.decode, view.stdout or "")
					info = view.code == 0 and ok and info or {}
					local base_branch = info.baseRefName or "main"
					state.pr_id = info.id
					state.base = "origin/" .. base_branch
					-- explicit refspec, so origin/<base> exists even if it isn't fetched normally
					local refspec = ("+refs/heads/%s:refs/remotes/origin/%s"):format(base_branch, base_branch)
					task.step("fetching " .. state.base)
					run({ "git", "fetch", "origin", refspec }, function()
						write_state(state)
						vim.cmd("checktime")
						apply_base(state)
						require("remark").start()
						task.done(("reviewing #%d against %s"):format(pr.number, state.base))
						files_cache = nil
						files_picker(state)
					end)
				end)
			end)
		end)
	end

	task.step("checking for local changes")
	run({ "git", "status", "--porcelain", "--untracked-files=no" }, function(status)
		if status.code ~= 0 or vim.trim(status.stdout or "") == "" then
			return checkout(nil)
		end
		local message = ("remark: before reviewing PR #%d"):format(pr.number)
		confirm("You have local changes", "Stash them and continue", function()
			task.set_total(6)
			task.step("stashing your changes")
			run({ "git", "stash", "push", "-m", message }, function(out)
				if out.code ~= 0 then
					task.fail("stash failed")
					return notify("git stash failed:\n" .. (out.stderr or ""), vim.log.levels.ERROR)
				end
				checkout(message)
			end)
		end, function()
			task.fail("cancelled")
		end)
	end)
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
		local task = new_task(("Finish #%d"):format(state.pr), state.stash and 2 or 1)
		task.step("switching back to " .. state.return_to)
		local args = state.detached and { "git", "switch", "--detach", state.return_to }
			or { "git", "switch", state.return_to }
		run(args, function(out)
			if out.code ~= 0 then
				task.fail("couldn't switch back")
				return notify("couldn't switch back:\n" .. (out.stderr or ""), vim.log.levels.ERROR)
			end

			-- delete the review branch unless something was committed on it
			local _, tip = git({ "rev-parse", state.branch })
			if tip == state.head then
				git({ "branch", "-D", state.branch })
			else
				notify(("kept branch %s, it has local commits"):format(state.branch), vim.log.levels.WARN)
			end

			if state.stash then
				task.step("restoring your stashed changes")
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
			files_cache = nil
			reset_base()
			vim.cmd("checktime")
			task.done(("finished reviewing #%d"):format(state.pr))
			require("remark").clear() -- asks before discarding leftover comments
		end)
	end)
end

local function update_pr(state)
	local task = new_task(("Update #%d"):format(state.pr), 3)
	task.step("checking for local edits")
	run({ "git", "status", "--porcelain", "--untracked-files=no" }, function(status)
		if status.code ~= 0 or vim.trim(status.stdout or "") ~= "" then
			task.fail("you have edits on the PR branch")
			return notify("commit or discard your edits on the PR branch first", vim.log.levels.WARN)
		end
		task.step("fetching the PR")
		run({ "git", "fetch", "origin", ("refs/pull/%d/head"):format(state.pr) }, function(out)
			if out.code ~= 0 then
				task.fail("fetching the PR failed")
				return notify("fetching the PR failed:\n" .. (out.stderr or ""), vim.log.levels.ERROR)
			end
			local _, new_head = git({ "rev-parse", "FETCH_HEAD" })
			if new_head == state.head then
				return task.done(("#%d is up to date"):format(state.pr))
			end
			-- the tree is clean and the branch is ours, so a hard reset also covers force-pushes
			task.step("checking out the new commits")
			run({ "git", "reset", "--hard", "FETCH_HEAD" }, function(reset)
				if reset.code ~= 0 then
					task.fail("checking out the new commits failed")
					return notify("git reset failed:\n" .. (reset.stderr or ""), vim.log.levels.ERROR)
				end
				state.head = new_head
				write_state(state)
				vim.cmd("checktime")
				apply_base(state)
				task.done(("updated #%d to %s"):format(state.pr, new_head:sub(1, 8)))
			end)
		end)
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

-- Comment with a GitHub suggestion: the commented lines prefilled in a
-- ```suggestion block to edit, and the cursor on the first line for a note.
-- GitHub offers to apply it when the comment lands inline on those lines.
local function suggest_selection()
	local l1, l2 = vim.fn.line("."), vim.fn.line(".")
	if vim.fn.mode():match("^[vV\22]") then
		l1, l2 = math.min(vim.fn.line("v"), l2), math.max(vim.fn.line("v"), l2)
		vim.cmd("normal! \27") -- leave visual mode
	end
	local code = vim.api.nvim_buf_get_lines(0, l1 - 1, l2, false)
	require("remark").comment({ line1 = l1, line2 = l2 })

	-- only fill a fresh comment box, never one with existing text or a draft
	local buf = vim.api.nvim_get_current_buf()
	if not vim.api.nvim_buf_get_name(buf):match("^remark://") then
		return
	end
	local current = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	if #current > 1 or (current[1] or "") ~= "" then
		return
	end
	local fence = "```"
	while vim.iter(code):any(function(line)
		return line:find(fence, 1, true) ~= nil
	end) do
		fence = fence .. "`"
	end
	local lines = { "", fence .. "suggestion" }
	vim.list_extend(lines, code)
	table.insert(lines, fence)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
end

---------------------------------------------------------------------------
-- Edits to suggestions: edit the PR's code in place, then turn each changed
-- block into a remark comment holding a ```suggestion, and put the file back
-- to the PR's version.
---------------------------------------------------------------------------

local function fenced(lines)
	local fence = "```"
	while vim.iter(lines):any(function(line)
		return line:find(fence, 1, true) ~= nil
	end) do
		fence = fence .. "`"
	end
	local out = { fence .. "suggestion" }
	vim.list_extend(out, lines)
	table.insert(out, fence)
	return out
end

-- the file as it is in the PR (HEAD of the review branch), nil if it isn't there
local function head_lines(path)
	local out = vim.system({ "git", "show", "HEAD:" .. path }, { text = true }):wait()
	if out.code ~= 0 then
		return nil
	end
	local lines = vim.split(out.stdout, "\n", { plain = true })
	if lines[#lines] == "" then
		table.remove(lines)
	end
	return lines
end

-- new-side line ranges GitHub lets you comment on: the PR's hunks with the
-- 3 lines of context it shows around them
local function commentable(state, path)
	local _, diff = git({ "diff", "-U3", "--merge-base", state.base, "HEAD", "--", top(path) })
	local ranges = {}
	for start, count in diff:gmatch("\n@@ %-%d+,?%d* %+(%d+),?(%d*) @@") do
		start, count = tonumber(start), tonumber(count ~= "" and count or "1")
		ranges[#ranges + 1] = { start, start + count - 1 }
	end
	return ranges
end

local function inside(ranges, l1, l2)
	for _, r in ipairs(ranges) do
		if l1 >= r[1] and l2 <= r[2] then
			return true
		end
	end
	return false
end

-- Turns the buffer's edits into suggestion blocks and reverts them in the
-- buffer, bottom up like an undo so existing comments keep their places.
-- Returns the blocks in file order, nil when the buffer matches the PR.
local function take_edits(state, buf, path)
	local old = head_lines(path)
	if not old then
		return nil, path .. " isn't in the PR, so it can't take suggestions"
	end
	local new = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	local diff = (vim.text and vim.text.diff) or vim.diff
	local hunks = diff(table.concat(old, "\n") .. "\n", table.concat(new, "\n") .. "\n", { result_type = "indices" })
	if #hunks == 0 then
		return nil
	end

	local ranges = commentable(state, path)
	local blocks = {}
	for _, h in ipairs(hunks) do
		local sa, ca, sb, cb = h[1], h[2], h[3], h[4]
		local added = vim.list_slice(new, sb, sb + cb - 1)
		local block
		if ca > 0 then
			block = { l1 = sa, l2 = sa + ca - 1, code = added }
		elseif sa > 0 then
			-- pure insertion: GitHub needs a line to hang it on, use the one above
			block = { l1 = sa, l2 = sa, code = vim.list_extend({ old[sa] }, added) }
		else
			block = { l1 = 1, l2 = 1, code = vim.list_extend(vim.list_slice(added), { old[1] }) }
		end
		block.replaced = vim.list_slice(old, block.l1, block.l2)
		block.buf, block.path = buf, path
		block.inline = inside(ranges, block.l1, block.l2)
		blocks[#blocks + 1] = block
	end

	for i = #hunks, 1, -1 do
		local sa, ca, sb, cb = hunks[i][1], hunks[i][2], hunks[i][3], hunks[i][4]
		local removed = vim.list_slice(old, sa, sa + ca - 1)
		if cb > 0 then
			vim.api.nvim_buf_set_lines(buf, sb - 1, sb - 1 + cb, false, removed)
		else
			vim.api.nvim_buf_set_lines(buf, sb, sb, false, removed)
		end
	end
	-- write the PR's version back to disk, skipping format-on-save and friends
	vim.api.nvim_buf_call(buf, function()
		vim.cmd("silent noautocmd write")
	end)
	return blocks
end

-- Opens a comment box per block, prefilled with its suggestion and the
-- cursor on the first line for a note. Closing the box without saving still
-- keeps the suggestion, just without a note.
local suggest_ns = vim.api.nvim_create_namespace("fredrik_review_suggest")

local function ask_notes(blocks, done)
	local i = 0
	local function next_block()
		i = i + 1
		local block = blocks[i]
		if not block then
			return done()
		end
		vim.api.nvim_set_current_buf(block.buf)
		vim.api.nvim_win_set_cursor(0, { block.l1, 0 })
		require("remark").comment({ line1 = block.l1, line2 = block.l2 })
		local fbuf, fwin = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
		if not vim.api.nvim_buf_get_name(fbuf):match("^remark://") then
			notify(("couldn't comment on %s:%d"):format(block.path, block.l1), vim.log.levels.WARN)
			return next_block()
		end
		-- lines that already have a comment: add the suggestion below its text
		local lines = vim.api.nvim_buf_get_lines(fbuf, 0, -1, false)
		local fresh = #lines <= 1 and (lines[1] or "") == ""
		local body = fenced(block.code)
		if fresh then
			table.insert(body, 1, "")
			vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, body)
			vim.api.nvim_win_set_cursor(fwin, { 1, 0 })
		else
			table.insert(body, 1, "")
			vim.api.nvim_buf_set_lines(fbuf, -1, -1, false, body)
		end
		-- show what the suggestion replaces under the text, so a removal (an
		-- empty block) or a long change still reads clearly
		local preview = {
			{ { #block.code == 0 and "removes these lines:" or "replaces these lines:", "Comment" } },
		}
		for _, line in ipairs(block.replaced) do
			preview[#preview + 1] = { { "- " .. line, "DiffDelete" } }
		end
		local last = vim.api.nvim_buf_line_count(fbuf) - 1
		vim.api.nvim_buf_set_extmark(fbuf, suggest_ns, last, 0, { virt_lines = preview })

		local where = ("%d/%d  %s:%d"):format(i, #blocks, block.path, block.l1)
		if #block.code == 0 then
			where = where .. ("  (removes %d line%s)"):format(#block.replaced, #block.replaced == 1 and "" or "s")
		end
		vim.api.nvim_win_set_config(fwin, { title = " Note for suggestion " .. where .. " ", title_pos = "center" })
		vim.api.nvim_create_autocmd("WinClosed", {
			pattern = tostring(fwin),
			once = true,
			callback = function()
				vim.schedule(function()
					if vim.api.nvim_buf_is_valid(fbuf) then
						vim.api.nvim_buf_clear_namespace(fbuf, suggest_ns, 0, -1)
					end
					if vim.api.nvim_buf_is_valid(fbuf) and vim.bo[fbuf].modified then
						vim.api.nvim_buf_call(fbuf, function()
							vim.cmd("silent write")
						end)
					end
					next_block()
				end)
			end,
		})
	end
	next_block()
end

local function convert_edits(bufs)
	local state = read_state()
	local root = repo_root()
	local blocks, problems = {}, {}
	for _, buf in ipairs(bufs) do
		local name = vim.api.nvim_buf_get_name(buf)
		local path = vim.fs.relpath(vim.uv.fs_realpath(root) or root, vim.uv.fs_realpath(name) or name)
		if path then
			local found, err = take_edits(state, buf, path)
			vim.list_extend(blocks, found or {})
			problems[#problems + 1] = err
		end
	end
	for _, err in ipairs(problems) do
		notify(err, vim.log.levels.WARN)
	end
	if #blocks == 0 then
		return false
	end
	local outside = #vim.tbl_filter(function(b)
		return not b.inline
	end, blocks)
	ask_notes(blocks, function()
		local msg = ("%d suggestion(s) added"):format(#blocks)
		if outside > 0 then
			msg = msg
				.. (", %d on lines the PR didn't change, so GitHub gets those as plain comments in the review text"):format(
					outside
				)
			return notify(msg, vim.log.levels.WARN)
		end
		notify(msg)
	end)
	return true
end

-- every buffer with edits plus every file with saved edits
local function edited_buffers()
	local bufs, seen = {}, {}
	local root = repo_root()
	local _, out = git({ "diff", "--name-only", "HEAD" })
	for path in out:gmatch("[^\n]+") do
		local buf = vim.fn.bufadd(root .. "/" .. path)
		vim.fn.bufload(buf)
		seen[buf] = true
		bufs[#bufs + 1] = buf
	end
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if not seen[buf] and vim.bo[buf].modified and vim.bo[buf].buftype == "" then
			bufs[#bufs + 1] = buf
		end
	end
	table.sort(bufs, function(a, b)
		return vim.api.nvim_buf_get_name(a) < vim.api.nvim_buf_get_name(b)
	end)
	return bufs
end

local function suggest_all_edits()
	if not read_state() then
		return notify("not reviewing a PR", vim.log.levels.WARN)
	end
	if not convert_edits(edited_buffers()) then
		notify("no edits to turn into suggestions")
	end
end

-- <leader>ms: in a PR review, turn this file's edits into suggestions;
-- otherwise (or with a selection) suggest on the selected lines by hand
local function suggest()
	local visual = vim.fn.mode():match("^[vV\22]")
	if not visual and read_state() and convert_edits({ vim.api.nvim_get_current_buf() }) then
		return
	end
	suggest_selection()
end

---------------------------------------------------------------------------
-- Saving comments: remark keeps them in memory only, so they're written to
-- the worktree's git dir every 30s and on exit, and can be restored after a
-- restart or crash.
---------------------------------------------------------------------------

local had_comments = false -- this nvim held comments, so 0 now means cleared
local last_saved = nil
-- a save from an earlier session is kept until it's restored or discarded
local handled_old_save, warned_old_save = false, false

local function saved_path()
	local ok, dir = git({ "rev-parse", "--absolute-git-dir" })
	return ok and (dir .. "/remark-comments.json") or nil
end

local function comment_count()
	local ok, session = pcall(require, "remark.session")
	return ok and #session.all() or 0
end

require("remark").register_exporter("save", function(review)
	local comments = {}
	for _, c in ipairs(review.comments) do
		comments[#comments + 1] = {
			path = vim.fn.fnamemodify(c.path, ":p"),
			start_line = c.start_line,
			end_line = c.end_line,
			text = c.text,
			code = c.code,
		}
	end
	local json = vim.json.encode({ saved_at = os.time(), comments = comments })
	local path = saved_path()
	if path and json ~= last_saved then
		vim.fn.writefile({ json }, path)
		last_saved = json
	end
end)

local function read_saved()
	local path = saved_path()
	if not path or vim.fn.filereadable(path) == 0 then
		return nil
	end
	local ok, saved = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), "\n"))
	return ok and saved and saved.comments and #saved.comments > 0 and saved or nil
end

-- the save from an earlier session, if it hasn't been dealt with yet
local function old_save()
	if handled_old_save or last_saved then
		return nil
	end
	return read_saved()
end

local function save_comments()
	local count = comment_count()
	if count > 0 then
		if old_save() then
			if not warned_old_save then
				warned_old_save = true
				notify(
					"not saving comments yet: restore or discard the saved ones from last time in <leader>mm first",
					vim.log.levels.WARN
				)
			end
			return
		end
		had_comments = true
		require("remark").export("save")
	elseif had_comments then
		-- cleared, sent and cleared, or finished: nothing left to keep
		local path = saved_path()
		if path then
			os.remove(path)
		end
		had_comments, last_saved = false, nil
	end
end

-- where a saved comment belongs now: its old lines if the code is unchanged,
-- else the nearest place the same code appears, else nil
local function relocate(lines, c)
	if not c.start_line then
		return nil
	end
	local code = c.code or {}
	local len = c.end_line - c.start_line + 1
	local function matches(at)
		for i = 1, #code do
			if lines[at + i - 1] ~= code[i] then
				return false
			end
		end
		return true
	end
	if #code == 0 or matches(c.start_line) then
		return c.start_line, c.end_line
	end
	local best
	for at = 1, #lines - #code + 1 do
		if matches(at) and (not best or math.abs(at - c.start_line) < math.abs(best - c.start_line)) then
			best = at
		end
	end
	if best then
		return best, best + len - 1
	end
end

-- recreate one comment by driving remark's comment box, as a user would
local function recreate(c)
	if vim.fn.filereadable(c.path) == 0 then
		return false
	end
	local buf = vim.fn.bufadd(c.path)
	vim.fn.bufload(buf)
	vim.bo[buf].buflisted = true
	vim.api.nvim_set_current_buf(buf)
	local l1, l2 = relocate(vim.api.nvim_buf_get_lines(buf, 0, -1, false), c)
	local text = c.text
	if l1 then
		vim.api.nvim_win_set_cursor(0, { l1, 0 })
		require("remark").comment({ line1 = l1, line2 = l2 })
	else
		if c.start_line then
			text = ("(was on lines %d-%d, which changed since)\n%s"):format(c.start_line, c.end_line, text)
		end
		require("remark").comment({ file = true })
	end
	local fbuf, fwin = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
	if not vim.api.nvim_buf_get_name(fbuf):match("^remark://") then
		return false
	end
	-- those lines already have a comment: keep it, add the saved text below
	local current = vim.api.nvim_buf_get_lines(fbuf, 0, -1, false)
	local fresh = #current <= 1 and (current[1] or "") == ""
	local lines = vim.split(text, "\n", { plain = true })
	if fresh then
		vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, lines)
	else
		table.insert(lines, 1, "")
		vim.api.nvim_buf_set_lines(fbuf, -1, -1, false, lines)
	end
	vim.cmd("silent write")
	vim.api.nvim_win_close(fwin, true)
	return true
end

local function restore_comments(saved)
	handled_old_save = true
	local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
	local restored, failed = 0, {}
	for _, c in ipairs(saved.comments) do
		if recreate(c) then
			restored = restored + 1
		else
			failed[#failed + 1] = vim.fn.fnamemodify(c.path, ":.") .. ": " .. vim.split(c.text, "\n")[1]
		end
		vim.api.nvim_set_current_win(win)
	end
	vim.api.nvim_set_current_buf(buf)
	vim.cmd("stopinsert") -- the comment box starts insert mode
	save_comments()
	notify(("restored %d comment(s)"):format(restored))
	if #failed > 0 then
		notify("couldn't restore (file gone?):\n" .. table.concat(failed, "\n"), vim.log.levels.WARN)
	end
end

local function discard_saved()
	handled_old_save = true
	local path = saved_path()
	if path then
		os.remove(path)
	end
	last_saved = nil
	notify("discarded the saved comments")
end

vim.uv.new_timer():start(30000, 30000, vim.schedule_wrap(save_comments))
vim.api.nvim_create_autocmd("VimLeavePre", { callback = save_comments })
vim.api.nvim_create_autocmd("VimEnter", {
	callback = function()
		vim.defer_fn(function()
			local saved = old_save()
			if saved then
				notify(("%d saved review comment(s) from %s, restore them from <leader>mm"):format(
					#saved.comments,
					os.date("%a %H:%M", saved.saved_at)
				))
			end
		end, 500)
	end,
})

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

	local saved = old_save()
	if saved then
		add(("Restore %d saved comment(s) from %s"):format(#saved.comments, os.date("%a %H:%M", saved.saved_at)), function()
			restore_comments(saved)
		end)
		add("Discard saved comments", discard_saved)
	end

	if state then
		add(("PR #%d: files (viewed progress)"):format(state.pr), function()
			files_picker(state)
		end)
		add(("PR #%d: show hunks"):format(state.pr), function()
			Snacks.picker.git_diff({ base = state.base })
		end)
		add(("PR #%d: turn my edits into suggestions"):format(state.pr), suggest_all_edits)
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
vim.keymap.set({ "n", "x" }, "<leader>ms", suggest, { desc = "Suggest a change (GitHub suggestion)" })
vim.keymap.set("n", "<leader>me", "<cmd>RemarkEdit<cr>", { desc = "Edit comment" })
vim.keymap.set("n", "<leader>mx", "<cmd>RemarkDelete<cr>", { desc = "Delete comment" })
vim.keymap.set("n", "<leader>mr", toggle_current_viewed, { desc = "Mark file viewed, go to next" })
vim.keymap.set("n", "<leader>ma", function()
	local state = read_state()
	if not state then
		return notify("not reviewing a PR, start one from <leader>mm", vim.log.levels.WARN)
	end
	-- after restarting nvim, put gitsigns back on the PR base, as the menu does
	if applied_base ~= state.base then
		apply_base(state)
	end
	files_picker(state)
end, { desc = "PR files (viewed progress)" })

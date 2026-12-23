-- Open the PR that introduced the current line. Asks GitHub which PR the blamed
-- commit belongs to, so it works for squash, rebase and merge commits alike.
local function open_line_pr()
	local function notify(msg, level)
		vim.notify(msg, level or vim.log.levels.WARN, { title = "Open PR" })
	end

	if vim.fn.executable("gh") == 0 then
		return notify("gh is not installed", vim.log.levels.ERROR)
	end

	-- resolve symlinks, so git runs in the repo the file really lives in
	local file = vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0))
	if not file then
		return notify("Not a file on disk")
	end
	local cwd = vim.fs.dirname(file)
	local lnum = vim.api.nvim_win_get_cursor(0)[1]

	local cmd = { "git", "blame", "--porcelain", "-L", lnum .. "," .. lnum }
	local stdin
	if vim.bo.modified then
		-- blame the buffer, since unsaved edits shift the line numbers
		local eol = vim.bo.fileformat == "dos" and "\r\n" or "\n"
		stdin = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), eol) .. eol
		vim.list_extend(cmd, { "--contents", "-" })
	end
	vim.list_extend(cmd, { "--", file })

	vim.system(cmd, { cwd = cwd, text = true, stdin = stdin }, vim.schedule_wrap(function(blame)
		local sha = blame.code == 0 and blame.stdout:match("^%x+")
		if not sha then
			return notify("git blame failed: " .. vim.trim(blame.stderr or ""), vim.log.levels.ERROR)
		end
		if sha:match("^0+$") then
			return notify("Line is not committed yet")
		end

		local short = sha:sub(1, 8)
		local api = { "gh", "api", "repos/{owner}/{repo}/commits/" .. sha .. "/pulls" }
		-- prefer the merged PR over open ones that also contain the commit
		vim.list_extend(api, { "--jq", "(map(select(.merged_at)) + .)[0].html_url // empty" })
		vim.system(api, { cwd = cwd, text = true }, vim.schedule_wrap(function(res)
			if res.code ~= 0 then
				return notify("PR lookup failed for " .. short .. ": " .. vim.trim(res.stderr or ""), vim.log.levels.ERROR)
			end
			local url = vim.trim(res.stdout)
			if url == "" then
				return notify("No PR found for " .. short)
			end
			vim.ui.open(url)
		end))
	end))
end

require("gitsigns").setup({
	signs = {
		add = { text = "+" },
		change = { text = "~" },
		delete = { text = "_" },
		topdelete = { text = "‾" },
		changedelete = { text = "~" },
	},
	current_line_blame = true,
	on_attach = function(_)
		local gs = package.loaded.gitsigns

		-- Navigation
		vim.keymap.set("n", "åc", function()
			if vim.wo.diff then
				return "åc"
			end
			vim.schedule(function()
				gs.next_hunk()
			end)
			return "<Ignore>"
		end, { expr = true })

		vim.keymap.set("n", "ÅC", function()
			if vim.wo.diff then
				return "Åc"
			end
			vim.schedule(function()
				gs.prev_hunk()
			end)
			return "<Ignore>"
		end, { expr = true })

		-- Actions
		vim.keymap.set("n", "<leader>gr", gs.reset_hunk, { desc = "Reset Hunk" })
		vim.keymap.set("n", "<leader>gR", gs.reset_buffer, { desc = "Reset Buffer" })
		vim.keymap.set("n", "<leader>gp", gs.preview_hunk, { desc = "Preview Hunk" })
		vim.keymap.set("n", "<leader>gS", gs.stage_hunk, { desc = "Stage Hunk" })
		vim.keymap.set("n", "<leader>go", open_line_pr, { desc = "Open PR for Line" })
		-- Deleted lines inline in the whole buffer, against the current base.
		-- Press again to close it.
		vim.keymap.set("n", "<leader>gD", function()
			gs.diffthis(nil, { unified = true })
		end, { desc = "Toggle Inline Diff" })

		-- Side-by-side diff against the current base (the PR base during a
		-- review). Press again to close it.
		vim.keymap.set("n", "<leader>gv", function()
			local closed = false
			for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
				local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
				if name:match("^gitsigns://") then
					vim.api.nvim_win_close(win, true)
					closed = true
				end
			end
			if closed then
				vim.cmd("diffoff!")
			else
				gs.diffthis()
			end
		end, { desc = "Toggle Diff Split" })
	end,
})

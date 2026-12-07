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

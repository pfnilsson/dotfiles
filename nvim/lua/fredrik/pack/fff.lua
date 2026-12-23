-- File and grep pickers. Everything else (git, LSP, buffers, explorer, ...)
-- stays on snacks, see fredrik.pack.snacks.
require("fff").setup({
	layout = {
		width = 1,
		height = 1,
		prompt_position = "top",
	},
	-- Match the navigation keys of the snacks pickers
	keymaps = {
		move_up = { "<Up>", "<C-p>", "<C-k>" },
		move_down = { "<Down>", "<C-n>", "<C-j>" },
	},
	mappings = {
		n = {
			["J"] = function()
				require("fff.picker_ui.picker_ui").scroll_preview_down()
			end,
			["K"] = function()
				require("fff.picker_ui.picker_ui").scroll_preview_up()
			end,
		},
	},
})

vim.keymap.set("n", "<leader><space>", function()
	require("fff").find_files()
end, { desc = "Find Files" })
vim.keymap.set("n", "<leader>/", function()
	require("fff").live_grep()
end, { desc = "Grep" })

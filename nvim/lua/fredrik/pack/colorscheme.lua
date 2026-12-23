require("catppuccin").setup({
	flavour = "mocha",
	transparent_background = false,
	term_colors = true,
	integrations = {
		cmp = true,
		gitsigns = true,
		nvimtree = true,
		treesitter = true,
	},
})
vim.cmd.colorscheme("catppuccin")

-- rust-analyzer marks the {} in format strings, but neither Neovim nor catppuccin colors them
vim.api.nvim_set_hl(0, "@lsp.type.formatSpecifier.rust", { link = "@punctuation.special" })

-- Same for the variables in them. Only inside strings, since treesitter knows better elsewhere
vim.api.nvim_create_autocmd("LspTokenUpdate", {
	group = vim.api.nvim_create_augroup("fredrik_rust_format_vars", { clear = true }),
	callback = function(args)
		local token = args.data.token
		if token.type ~= "variable" or vim.bo[args.buf].filetype ~= "rust" then
			return
		end
		for _, c in ipairs(vim.treesitter.get_captures(args.buf, { token.line, token.start_col })) do
			if c.capture == "string" then
				vim.lsp.semantic_tokens.highlight_token(token, args.buf, args.data.client_id, "@variable")
				return
			end
		end
	end,
})

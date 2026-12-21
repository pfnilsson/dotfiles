local null_ls = require("null-ls")
local large_repo = require("fredrik.core.large_repo")

null_ls.setup({
	sources = {
		-- Off in repos flagged `nvim.largeRepo`
		null_ls.builtins.diagnostics.golangci_lint.with({
			runtime_condition = function(params)
				local root = vim.fs.root(params.bufname, ".git")
				return not (root and large_repo.is_large(root))
			end,
		}),
	},
})

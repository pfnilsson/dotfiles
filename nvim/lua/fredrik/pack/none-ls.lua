local null_ls = require("null-ls")
local large_repo = require("fredrik.core.large_repo")

null_ls.setup({
	sources = {
		-- Off in repos flagged `nvim.largeRepo` (see fredrik/core/large_repo.lua). The
		-- builtin runs `golangci-lint run` with no path from the go.mod root, so
		-- every save lints ./... of the whole monorepo (minutes of CPU, 10+ GB),
		-- and plain `go` can't see Bazel-generated code, so most of the output is
		-- false `typecheck` errors. gopls already provides staticcheck.
		null_ls.builtins.diagnostics.golangci_lint.with({
			runtime_condition = function(params)
				local root = vim.fs.root(params.bufname, ".git")
				return not (root and large_repo.is_large(root))
			end,
		}),
	},
})

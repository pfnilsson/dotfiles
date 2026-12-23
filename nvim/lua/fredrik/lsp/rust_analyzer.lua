local M = {}
function M.setup(capabilities)
	vim.lsp.config("rust_analyzer", {
		capabilities = capabilities,
		settings = {
			["rust-analyzer"] = {
				-- the default is `cargo check`, which leaves out clippy's lints
				check = { command = "clippy" },
			},
		},
	})
	vim.lsp.enable("rust_analyzer")
end

return M

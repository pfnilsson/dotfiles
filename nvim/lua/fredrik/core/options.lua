-- Enable line numbers
vim.opt.number = true
vim.opt.relativenumber = true

-- Set indentation
vim.opt.expandtab = true -- Use spaces instead of tabs
vim.opt.shiftwidth = 4 -- Number of spaces for each indentation step
vim.opt.tabstop = 4 -- Number of spaces that a <Tab> counts for
vim.opt.softtabstop = 4
vim.opt.smartindent = true

-- Disable unused providers
vim.g.loaded_ruby_provider = 0
vim.g.loaded_perl_provider = 0

-- Leave at least 5 lines above/below cursor
vim.opt.scrolloff = 5

-- no line wrapping
vim.opt.wrap = false
vim.opt.linebreak = false
vim.opt.breakindent = false
vim.opt.textwidth = 0

-- store undo history
vim.opt.undodir = os.getenv("HOME") .. "/.vim/undodir"
vim.opt.undofile = true

-- reload externally changed files
vim.opt.autoread = true

-- don't use swap files or backup
vim.opt.swapfile = false
vim.opt.backup = false

-- use all the colors
vim.opt.termguicolors = true

-- update every 50ms instead of default 4000ms
vim.opt.updatetime = 50

-- use single statusline
vim.opt.laststatus = 3

-- use smartcase search
vim.opt.ignorecase = true
vim.opt.smartcase = true

-- short inline diagnostics on every other line; the cursor line swaps to the
-- full message drawn below it (current_line = false needs nvim 0.12+)
vim.diagnostic.config({
	virtual_text = { current_line = false },
	virtual_lines = { current_line = true },
	signs = true,
	underline = true,
	update_in_insert = false,
})

-- Neovim leaves diagnostic messages up in insert mode until the first change,
-- so hide all of them (inline text and virtual lines) as soon as insert starts
-- and redraw on leaving. Signs and underlines stay put.
local diagnostic_insert = vim.api.nvim_create_augroup("DiagnosticInsert", { clear = true })
vim.api.nvim_create_autocmd("InsertEnter", {
	group = diagnostic_insert,
	callback = function(args)
		for ns in pairs(vim.diagnostic.get_namespaces()) do
			vim.diagnostic.handlers.virtual_text.hide(ns, args.buf)
			vim.diagnostic.handlers.virtual_lines.hide(ns, args.buf)
		end
	end,
})
vim.api.nvim_create_autocmd("InsertLeave", {
	group = diagnostic_insert,
	callback = function(args)
		vim.diagnostic.show(nil, args.buf)
	end,
})

-- make Ctrl+x & ctrl+a unsigned
vim.o.nrformats = "unsigned"

-- improve alignment for diff view
vim.opt.diffopt:append({ "linematch:60" })

require("vim._core.ui2").enable({})

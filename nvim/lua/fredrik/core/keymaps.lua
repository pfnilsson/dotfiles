----------------------------------------------------------
-- Leader Key Setup
-----------------------------------------------------------
vim.g.mapleader = " "
vim.g.maplocalleader = " "

local opts = { noremap = true, silent = true }

-- Disable <Space> as a key
vim.keymap.set("n", "<Space>", "<Nop>", opts)
vim.keymap.set("x", "<Space>", "<Nop>", opts)
vim.keymap.set("o", "<Space>", "<Nop>", opts)

-----------------------------------------------------------
-- General Keymaps
-----------------------------------------------------------

-- Diagnostic navigation

-- Go to previous diagnostic
vim.keymap.set("n", "ÅD", function()
	vim.diagnostic.jump({ count = -1 })
end, { desc = "Go to previous diagnostic" })

-- Go to next diagnostic
vim.keymap.set("n", "åd", function()
	vim.diagnostic.jump({ count = 1 })
end, { desc = "Go to next diagnostic" })

-- Go to previous error
vim.keymap.set("n", "ÅE", function()
	vim.diagnostic.jump({ count = -1, severity = vim.diagnostic.severity.ERROR })
end, { desc = "Go to previous error" })

-- Go to next error
vim.keymap.set("n", "åe", function()
	vim.diagnostic.jump({ count = 1, severity = vim.diagnostic.severity.ERROR })
end, { desc = "Go to next error" })

-- Go to previous warning
vim.keymap.set("n", "ÅW", function()
	vim.diagnostic.jump({ count = -1, severity = vim.diagnostic.severity.WARN })
end, { desc = "Go to previous warning" })

-- Go to next warning
vim.keymap.set("n", "åw", function()
	vim.diagnostic.jump({ count = 1, severity = vim.diagnostic.severity.WARN })
end, { desc = "Go to next warning" })

-- Go to previous hint
vim.keymap.set("n", "ÅH", function()
	vim.diagnostic.jump({ count = -1, severity = vim.diagnostic.severity.HINT })
end, { desc = "Go to previous hint" })

-- Go to next hint
vim.keymap.set("n", "åh", function()
	vim.diagnostic.jump({ count = 1, severity = vim.diagnostic.severity.HINT })
end, { desc = "Go to next hint" })

-- Go to previous information
vim.keymap.set("n", "ÅI", function()
	vim.diagnostic.jump({ count = -1, severity = vim.diagnostic.severity.INFO })
end, { desc = "Go to previous information" })

-- Go to next information
vim.keymap.set("n", "åi", function()
	vim.diagnostic.jump({ count = 1, severity = vim.diagnostic.severity.INFO })
end, { desc = "Go to next information" })

-- Go to next blank line
vim.keymap.set("n", "åb", function()
	vim.fn.search("^\\s*$", "W")
end, { desc = "Next blank line" })

-- Go to previous blank line
vim.keymap.set("n", "ÅB", function()
	vim.fn.search("^\\s*$", "bW")
end, { desc = "Previous blank line" })

-- Next section
vim.keymap.set({ "n", "x", "o" }, "åå", "]]", { desc = "Next section (åå)" })

-- Previous section
vim.keymap.set({ "n", "x", "o" }, "ÅÅ", "[[", { desc = "Previous section (ÅÅ)" })

-- Save the file
vim.keymap.set("n", "<leader>w", ":write<CR>", { noremap = true, silent = true, desc = "Save File" })
vim.keymap.set("n", "<leader>W", ":wa<CR>", { noremap = true, silent = true, desc = "Save All" })

-- Remap End of Line to be Shift+4 like on a US keyboard layout
vim.keymap.set({ "n", "v", "o" }, "€", "$", { noremap = true, silent = true })
vim.keymap.set({ "n", "v", "o" }, "¤", "$", { noremap = true, silent = true })

-- Remap ^ to " to make it easier to press on a swedish keyboard
vim.keymap.set({ "n", "v", "o" }, '"', "^", { noremap = true, silent = true })
vim.keymap.set("s", '"', '"', { noremap = true, silent = true }) -- explicitly bind back for SELECT mode

-- Remap ~ to § to use the same key as US keyboard
vim.keymap.set({ "n", "v" }, "§", "~", { noremap = true, silent = true })

-- Fix all with <leader>cf
local function fixAll()
	vim.lsp.buf.code_action({
		context = { only = { "source.fixAll" }, diagnostics = {} },
		apply = true,
		async = false,
	})
end
vim.keymap.set("n", "<leader>cf", fixAll, { desc = "Fix All" })

-- Organize imports with <leader>co
local function organizeImports()
	vim.lsp.buf.code_action({
		context = { only = { "source.organizeImports" }, diagnostics = {} },
		apply = true,
		async = false,
	})
end
vim.keymap.set("n", "<leader>co", organizeImports, { desc = "Organize Imports" })

-- LSP rename with <leader>cr
vim.keymap.set("n", "<leader>cr", vim.lsp.buf.rename, { desc = "LSP Rename" })

-- See available code actions
vim.keymap.set({ "n", "v" }, "<leader>ca", vim.lsp.buf.code_action, { desc = "See available code actions" })

-- Unbind F1
vim.keymap.set("n", "<F1>", "<nop>", { noremap = true, silent = true })

-- Allowing moving selection up and down in visual mode
vim.keymap.set("v", "J", ":m '>+1<CR>gv=gv")
vim.keymap.set("v", "K", ":m '<-2<CR>gv=gv")

-- Cursor stays in place after line join
vim.keymap.set("n", "J", "mzJ`z")

-- Half page up/down centers on cursor
vim.keymap.set("n", "<C-d>", "<C-d>zz")
vim.keymap.set("n", "<C-u>", "<C-u>zz")

-- Search matches stay centered when going through
vim.keymap.set("n", "n", "nzzzv")
vim.keymap.set("n", "N", "Nzzzv")

-- <leader>D delete into void registry
vim.keymap.set({ "n", "v" }, "<leader>D", '"_d')

-- y/Y/p/P use the system clipboard unless a register is given explicitly
-- (so "ayy still yanks into register a). d/c/x keep using vim's own register,
-- which means deletes never overwrite the system clipboard.
local function clipboard(keys)
	return function()
		return (vim.v.register == '"' and '"+' or "") .. keys
	end
end
vim.keymap.set({ "n", "x" }, "y", clipboard("y"), { expr = true })
vim.keymap.set("n", "Y", clipboard("y$"), { expr = true })
vim.keymap.set({ "n", "x" }, "p", clipboard("p"), { expr = true })
vim.keymap.set({ "n", "x" }, "P", clipboard("P"), { expr = true })

-- <leader>y/Y to yank to vim's register only (skips the system clipboard)
vim.keymap.set({ "n", "x" }, "<leader>y", "y")
vim.keymap.set("n", "<leader>Y", "y$")

-- <leader>p/P to paste from vim's register (last yank or delete)
vim.keymap.set({ "n", "x" }, "<leader>p", "p")
vim.keymap.set("n", "<leader>P", "]p")

-- Paste vim's register over highlight without losing its value
vim.keymap.set("x", "<leader>P", [["_dP]])

-- <leader>C to copy from neovim register to system clipboard
vim.keymap.set("n", "<leader>C", function()
	vim.fn.setreg("+", vim.fn.getreg('"'))
end, { noremap = true, silent = true })

-- <leader>ay to yank entire buffer to system clipboard
vim.keymap.set("n", "<leader>ay", ":%yank +<CR>", { noremap = true, silent = true })

-- <leader>aY to yank entire buffer to vim's register
vim.keymap.set("n", "<leader>aY", ":%yank<CR>", { noremap = true, silent = true })

-- <leader>ap to paste over entire buffer from system clipboard
vim.keymap.set("n", "<leader>ap", ":%delete _<CR>:0put +<CR>", { noremap = true, silent = true })

-- <leader>aP to paste over entire buffer from vim's register
vim.keymap.set("n", "<leader>aP", ':%delete _<CR>:0put "<CR>', { noremap = true, silent = true })

-- <leader>av to select entire buffer
vim.keymap.set("n", "<leader>av", "ggVG", { noremap = true, silent = true })

-- Remap V to v$h
vim.keymap.set("n", "V", "v$h", { noremap = true, silent = true })

-- Remap vv to V
vim.keymap.set("n", "vv", "V", { noremap = true, silent = true })

-- make sure C-c is equivalent to <Esc> inserting in visual block mode
vim.keymap.set("i", "<C-c>", "<Esc>")

-- disable entry in to Ex mode
vim.keymap.set("n", "Q", "<nop>")

-- C-l move right in insert mode
vim.keymap.set("i", "<C-l>", "<Right>", { noremap = true, silent = true })

-- Quickfix binds
vim.keymap.set("n", "<C-j>", "<cmd>cnext<CR>zz")
vim.keymap.set("n", "<C-k>", "<cmd>cprev<CR>zz")

-- Function to toggle the Quickfix List
local function toggle_quickfix()
	-- Iterate through all open windows
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		local buf = vim.api.nvim_win_get_buf(win)
		if vim.bo[buf].buftype == "quickfix" then
			-- If Quickfix window is found, close it
			vim.api.nvim_win_close(win, true)
			return
		end
	end
	-- If Quickfix window is not open, open it
	vim.cmd("copen")
end
vim.keymap.set("n", "<leader>q", toggle_quickfix, { noremap = true, silent = true, desc = "Toggle Quickfix list" })

-- Rebind <C-o> since some plugin removes it
vim.keymap.set("i", "<C-o>", "<C-o>", { noremap = true, silent = true })

-- <C-d> deletes a character to the right in insert mode (like <Del>)
vim.keymap.set("i", "<C-d>", "<C-o>x", { noremap = true, silent = true })

-- Escape removes search highlighting in normal mode
vim.keymap.set("n", "<Esc>", ":nohlsearch<CR>", { noremap = true, silent = true })

-- set alt_gr/right_option + the key left of backspace to toggle alternate buffer
for _, lhs in ipairs({ "<F23>", "<S-F11>" }) do
	vim.keymap.set("n", lhs, ":b#<CR>", { noremap = true, silent = true })
end

-- Quit with <leader>Q
vim.keymap.set("n", "<leader>Q", ":q<CR>")

-- Open current buffer in browser
local open_cmd = "xdg-open"
local tmp_file = "/tmp/neovim.html"

-- Create a key mapping to convert the current buffer to HTML and open it in the browser.
vim.api.nvim_set_keymap(
	"n",
	"<leader>cx",
	":TOhtml<CR>:w! " .. tmp_file .. "<CR>:silent !" .. open_cmd .. " " .. tmp_file .. "<CR>:bd!<CR>",
	{ noremap = true, silent = true }
)

-- Replace word / current selection with <leader>s
vim.keymap.set(
	"n",
	"<leader>s",
	[[:%s/\<<C-r><C-w>\>/<C-r><C-w>/gc<Left><Left><Left>]],
	{ desc = "Substitute occurences of current word" }
)

-- Replace visual selection in buffer with <leader>s
vim.keymap.set("x", "<leader>s", function()
	vim.cmd('normal! "zy')
	local selection = vim.fn.getreg("z")
	local escaped_selection = vim.fn.escape(selection, "/\\.*$^~[]")
	local cmd = string.format("%%s/%s/%s/gc", escaped_selection, escaped_selection)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(":" .. cmd, true, false, true), "n", false)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(string.rep("<left>", 3), true, false, true), "n", false)
end)

-- Search and replace whole repo with <leader>S
vim.keymap.set("x", "<leader>S", function()
	vim.cmd('normal! "zy')
	local selection = vim.fn.getreg("z")
	local escaped_selection = vim.fn.escape(selection, "/\\.*$^~[]")
	local files = vim.fn.systemlist("rg -l " .. escaped_selection)

	local items = {}
	for _, filename in ipairs(files) do
		table.insert(items, { filename = filename, lnum = 1, col = 1, text = "" })
	end
	vim.fn.setqflist({}, " ", { title = "Repo-replace", items = items })

	local cmd = "cfdo %s/" .. escaped_selection .. "/" .. escaped_selection .. "/gc | update"
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(":" .. cmd, true, false, true), "n", false)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(string.rep("<left>", 12), true, false, true), "n", false)
end, { desc = "Repo wide replace: use visual selection as search, confirm each match" })

-- <leader>ce to copy the diagnostics on the cursor line to the system clipboard,
-- or the full :messages history if the line has none.
vim.keymap.set("n", "<leader>ce", function()
	local lnum = vim.api.nvim_win_get_cursor(0)[1] - 1
	local diagnostics = vim.diagnostic.get(0, { lnum = lnum })

	if #diagnostics > 0 then
		table.sort(diagnostics, function(a, b)
			return a.col < b.col
		end)
		local messages = {}
		for _, d in ipairs(diagnostics) do
			-- same "code: message" text the virtual lines show
			table.insert(messages, d.code and string.format("%s: %s", d.code, d.message) or d.message)
		end
		vim.fn.setreg("+", table.concat(messages, "\n"))
		vim.notify(
			string.format("Copied %d diagnostic%s", #diagnostics, #diagnostics == 1 and "" or "s"),
			vim.log.levels.INFO
		)
		return
	end

	vim.cmd("redir @+ | silent! messages | redir END")
	vim.notify("Copied entire :messages history", vim.log.levels.INFO)
end, {
	noremap = true,
	silent = true,
	desc = "Copy cursor-line diagnostics or full messages log",
})

-- Keep visual selection when indenting in visual mode
vim.keymap.set("x", ">", ">gv", { noremap = true })
vim.keymap.set("x", "<", "<gv", { noremap = true })

-- Copy current relative file path to system clipboard
vim.keymap.set("n", "<leader>cp", function()
	local rel = vim.fn.fnamemodify(vim.fn.expand("%:p"), ":.")
	vim.fn.setreg("+", rel)
end, { desc = "Copy file path relative to cwd to clipboard" })

-- Undotree (native in Neovim 0.12, opt package)
vim.cmd.packadd("nvim.undotree")
vim.keymap.set("n", "<leader>u", function()
	require("undotree").open({ command = math.floor(vim.api.nvim_win_get_width(0) / 4) .. "vnew" })
end, { desc = "Toggle Undotree" })

-- <Esc><Esc> enters normal mode in terminal
vim.keymap.set("t", "<Esc><Esc>", [[<C-\><C-n>]], { desc = "Terminal normal" })

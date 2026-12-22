-- Make y/yy/Y in Claude's terminal yank without the TUI's hard wraps and indents.
-- ccyank (https://github.com/pfnilsson/ccyank) looks up the original text in the
-- session transcript. Without a match, guess the joins from the window width.
--
-- Hooks the yank instead of mapping keys, so motions, counts and highlighting stay
-- native. Only touches yanks to the system clipboard in sidekick buffers: blockwise
-- yanks, named registers and <leader>y (vim's register) keep the text as displayed.

-- Claude's bullet, replaced by spaces of the same width
local function strip_bullet(line)
	return (line:gsub("^⏺ ", "  "):gsub("^● ", "  "):gsub("%s+$", ""))
end

-- The directory Claude was started in, from "term://{cwd}//{pid}:{cmd}"
local function claude_cwd()
	local dir = vim.api.nvim_buf_get_name(0):match("^term://(.-)//%d+:")
	dir = dir and vim.fn.expand(dir)
	return dir and vim.fn.isdirectory(dir) == 1 and dir or vim.fn.getcwd()
end

local function original(sel)
	if vim.fn.executable("ccyank") == 0 then
		return nil
	end
	local r = vim.system({ "ccyank" }, { stdin = table.concat(sel, "\n"), cwd = claude_cwd() }):wait(1000)
	return r.code == 0 and r.stdout ~= "" and r.stdout or nil
end

local function guess(sel, top)
	local full = vim.api.nvim_buf_get_lines(0, top - 1, top - 1 + #sel, false)
	local win = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
	local limit = win.width - win.textoff - 4 -- raise 4 if wraps are missed

	-- smallest shared indent
	local indent = math.huge
	for i, l in ipairs(full) do
		full[i] = strip_bullet(l)
		if full[i] ~= "" then
			indent = math.min(indent, #full[i]:match("^ *"))
		end
	end

	local out = {}
	for i, l in ipairs(sel) do
		l = strip_bullet(l)
		l = l:sub(math.min(#l:match("^ *"), indent) + 1)
		local prev, word = full[i - 1], full[i]:match("%S+")
		local wrapped = prev
			and prev ~= ""
			and word
			and not prev:match("\\$")
			and not full[i]:match("^%s*[-*#>|] ")
			and not full[i]:match("^%s*%d+[.)] ")
			and vim.fn.strdisplaywidth(prev .. " " .. word) > limit
		if wrapped then
			out[#out] = out[#out] .. " " .. vim.trim(l)
		else
			out[#out + 1] = l
		end
	end
	return table.concat(out, "\n")
end

vim.api.nvim_create_autocmd("FileType", {
	group = vim.api.nvim_create_augroup("CcYank", { clear = true }),
	pattern = "sidekick_terminal",
	callback = function(ev)
		vim.api.nvim_clear_autocmds({ group = "CcYank", event = "TextYankPost", buffer = ev.buf })
		vim.api.nvim_create_autocmd("TextYankPost", {
			group = "CcYank",
			buffer = ev.buf,
			callback = function()
				local e = vim.v.event
				local reg, sel = e.regname, e.regcontents
				if e.operator ~= "y" or (reg ~= "+" and reg ~= "*") or e.regtype:sub(1, 1) == "\22" then
					return
				end
				vim.fn.setreg(reg, original(sel) or guess(sel, vim.fn.line("'[")), "v")
			end,
		})
	end,
})

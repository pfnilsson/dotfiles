-- Per-repo opt-in for slow-monorepo workarounds:
--   git config nvim.largeRepo true
-- Set it in the shared git config (for a bare-repo layout, the bare repo's
-- `config`) and every worktree inherits it.
--
-- Answers are cached per git root for the session, so restart nvim after
-- changing the setting.
local M = {}

local cache = {}

---@param root string any directory inside the repository (normally the git root)
---@return boolean
function M.is_large(root)
	if cache[root] == nil then
		local out = vim.system({ "git", "-C", root, "config", "--type=bool", "nvim.largeRepo" }, { text = true }):wait()
		cache[root] = vim.trim(out.stdout or "") == "true"
	end
	return cache[root]
end

return M

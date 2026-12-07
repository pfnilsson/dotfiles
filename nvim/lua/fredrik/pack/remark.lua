require("remark").setup({
	-- "run" creates the pending review directly instead of copying a gh command
	github = { mode = "run", open = true },
})

-- Send the review to the sidekick Claude window. Passed as `text` rather than
-- `msg` so sidekick doesn't expand `{...}` templates inside code snippets.
require("remark").register_exporter("sidekick", function(review)
	if #review.comments == 0 then
		return vim.notify("remark: no comments to send", vim.log.levels.WARN)
	end
	local lines = require("remark.exporters.text").lines(review)
	local text = vim.tbl_map(function(line)
		return { { line } }
	end, lines)
	require("sidekick.cli").send({ name = "claude", text = text, focus = true })
end)

local map = vim.keymap.set
map({ "n", "x" }, "<leader>mc", "<cmd>RemarkComment<cr>", { desc = "Remark: comment line/selection" })
map("n", "<leader>mf", "<cmd>RemarkComment!<cr>", { desc = "Remark: comment file" })
map("n", "<leader>ml", "<cmd>RemarkComments<cr>", { desc = "Remark: list comments" })
map("n", "<leader>me", "<cmd>RemarkEdit<cr>", { desc = "Remark: edit comment" })
map("n", "<leader>mx", "<cmd>RemarkDelete<cr>", { desc = "Remark: delete comment" })
map("n", "<leader>mv", "<cmd>RemarkView<cr>", { desc = "Remark: view review" })
map("n", "<leader>md", "<cmd>RemarkExport sidekick<cr>", { desc = "Remark: send review to Claude" })
map("n", "<leader>my", "<cmd>RemarkDone<cr>", { desc = "Remark: copy review to clipboard" })
map("n", "<leader>mg", "<cmd>RemarkExport github<cr>", { desc = "Remark: GitHub pending review" })
map("n", "<leader>mC", "<cmd>RemarkClear<cr>", { desc = "Remark: clear all comments" })

-- PR review mode: diff gitsigns against the merge-base with the PR's target branch
local function pr_base()
	local out = vim.system({ "gh", "pr", "view", "--json", "baseRefName", "-q", ".baseRefName" }, { text = true })
		:wait()
	local branch = out.code == 0 and vim.trim(out.stdout) or "main"
	return "origin/" .. branch
end

map("n", "<leader>mb", function()
	local base = pr_base()
	local out = vim.system({ "git", "merge-base", "HEAD", base }, { text = true }):wait()
	local mb = out.code == 0 and vim.trim(out.stdout) or base
	require("gitsigns").change_base(mb, true)
	vim.notify("gitsigns base: " .. base)
end, { desc = "Remark: diff against PR base" })
map("n", "<leader>mB", function()
	require("gitsigns").reset_base(true)
	vim.notify("gitsigns base: index")
end, { desc = "Remark: reset gitsigns base" })
map("n", "<leader>mh", function()
	Snacks.picker.git_diff({ base = pr_base() })
end, { desc = "Remark: PR hunks" })

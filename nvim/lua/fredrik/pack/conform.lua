local util = require("conform.util")

-- Directory names that may hold a project-local virtualenv, searched in every parent of the file being formatted.
-- Add names here (same pair as lsp/ty.lua's detect_python). $VIRTUAL_ENV is used as a fallback.
local VENV_DIRS = { ".venv", "venv" }

-- Resolve a python tool from the project's own venv so the version matches what the repo pins, then from the
-- active $VIRTUAL_ENV, then from PATH. conform's find_executable walks up from the file for each relative path.
local function from_venv(tool)
	return function(self, ctx)
		local paths = {}
		for _, dir in ipairs(VENV_DIRS) do
			table.insert(paths, dir .. "/bin/" .. tool)
		end
		local active = vim.env.VIRTUAL_ENV
		if active and active ~= "" and vim.fn.executable(active .. "/bin/" .. tool) == 1 then
			table.insert(paths, active .. "/bin/" .. tool)
		end
		return util.find_executable(paths, tool)(self, ctx)
	end
end

local function read_file(path)
	local f = path and io.open(path, "r")
	if not f then
		return nil
	end
	local content = f:read("*a")
	f:close()
	return content
end

local function nearest_file(bufnr, name)
	local dir = vim.fs.dirname(vim.api.nvim_buf_get_name(bufnr))
	return vim.fs.find(name, { upward = true, path = dir, type = "file" })[1]
end

-- True if the repo itself asks for `tool`: a [tool.<tool>] table in the nearest pyproject.toml, or a pre-commit hook.
local function repo_uses(bufnr, tool)
	local pyproject = read_file(nearest_file(bufnr, "pyproject.toml"))
	if pyproject and pyproject:find("%[tool%." .. tool .. "[%].]") then
		return true
	end
	local precommit = read_file(nearest_file(bufnr, ".pre-commit-config.yaml"))
	return precommit ~= nil
		and (precommit:find("id:%s*" .. tool .. "%f[%W]") ~= nil or precommit:find("/" .. tool .. "%f[%W]") ~= nil)
end

require("conform").setup({
	formatters = {
		black = { command = from_venv("black") },
		isort = { command = from_venv("isort") },
	},
	formatters_by_ft = {
		go = { "gofumpt" },
		-- Repo asks for black: run black (and isort if the repo uses it) from the project venv, and never hand the
		-- buffer to the LSP, so a missing black produces a warning instead of silently formatting with ruff's defaults.
		-- Otherwise return no formatters, which falls back to the LSP (ruff) via default_format_opts below.
		python = function(bufnr)
			if not repo_uses(bufnr, "black") then
				return {}
			end
			local formatters = {}
			if repo_uses(bufnr, "isort") then
				table.insert(formatters, "isort")
			end
			table.insert(formatters, "black")
			formatters.lsp_format = "never"
			return formatters
		end,
		sql = { "sleek" },
		lua = { "stylua" },
	},
	-- Lowest priority default: a per-filetype lsp_format (see python above) wins over this, but not over anything
	-- passed to conform.format() directly, so keep lsp_format out of format_on_save.
	default_format_opts = {
		lsp_format = "fallback",
	},
	format_on_save = {
		timeout_ms = 600,
	},
})

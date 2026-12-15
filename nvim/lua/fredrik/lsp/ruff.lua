local M = {}

local function read_file(path)
	local f = path and io.open(path, "r")
	if not f then
		return nil
	end
	local content = f:read("*a")
	f:close()
	return content
end

-- Value of `line-length` / `line_length` inside a `[tool.<tool>]` table of a pyproject.toml, as a number.
local function tool_line_length(pyproject, tool)
	local start = pyproject:find("%[tool%." .. tool .. "%]")
	if not start then
		return nil
	end
	local body = pyproject:sub(start + #tool + 7)
	local next_table = body:find("\n%[")
	if next_table then
		body = body:sub(1, next_table)
	end
	return tonumber(body:match("line[-_]length%s*=%s*(%d+)"))
end

-- Ruff only reads its own config, so a repo that configures just black/isort (e.g. line-length = 119) gets ruff's
-- default of 88 and a wall of E501. When the repo has no ruff config at all, borrow the line length from black/isort.
-- Never override a repo's own ruff config: editor settings win over config files in ruff server.
local function borrowed_line_length(root)
	local found = function(names)
		return vim.fs.find(names, { upward = true, path = root, type = "file" })[1]
	end
	if found({ "ruff.toml", ".ruff.toml" }) then
		return nil
	end
	local pyproject = read_file(found({ "pyproject.toml" }))
	if not pyproject or pyproject:find("%[tool%.ruff[%].]") then
		return nil
	end
	return tool_line_length(pyproject, "black") or tool_line_length(pyproject, "isort")
end

function M.setup(capabilities)
	vim.lsp.config("ruff", {
		capabilities = capabilities,
		init_options = {
			settings = {
				lint = {
					select = { "E", "F", "W", "I", "N", "UP", "B", "A", "C4", "SIM", "RUF" },
				},
			},
		},
		before_init = function(params, config)
			-- rootUri is vim.NIL (truthy userdata) for files outside any project: borrow nothing there, and
			-- don't fall back to the cwd, which could belong to an unrelated repo.
			if type(params.rootUri) ~= "string" then
				return
			end
			local line_length = borrowed_line_length(vim.uri_to_fname(params.rootUri))
			if line_length then
				config.init_options.settings.lineLength = line_length
			end
		end,
		on_init = function(client)
			client.server_capabilities.hoverProvider = false
		end,
	})
	vim.lsp.enable("ruff")
end

return M

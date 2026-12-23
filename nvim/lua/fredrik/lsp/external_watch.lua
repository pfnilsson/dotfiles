-- Tells language servers about files changed outside Neovim (agents, git, codegen) on Linux.
--
-- Neovim doesn't offer file watching to servers on Linux, and its own backends miss files in directories that
-- are created, moved or replaced in one go. So this keeps an index of every directory under a client's root,
-- each with its own inotify watch, and rescans a directory whenever it (re)appears.
local M = {}

local uv = vim.uv

local CREATED, CHANGED, DELETED = 1, 2, 3 -- lsp.FileChangeType
local SLICE_NS = 10 * 1e6 -- work at most this long before letting the editor breathe
-- The kernel queues 16384 inotify events by default and drops the rest, which libuv doesn't tell us about. After
-- this many events in one go (e.g. switching branches in a big repo), look for changes that were missed.
local BURST_EVENTS = 4000

local roots = {} -- root_dir -> state
local orphans = {} -- bufnr -> names of the clients detached when the buffer's file disappeared
local warned_no_map = {} -- client name -> true

local DEFAULT_IGNORED_DIRS = {
	[".git"] = true,
	["node_modules"] = true,
	["vendor"] = true,
	[".hg"] = true,
	[".svn"] = true,
	["target"] = true, -- rust-analyzer
	["__pycache__"] = true, -- python
	[".venv"] = true, -- python
	["venv"] = true, -- python
	[".zig-cache"] = true, -- zig
	["zig-cache"] = true, -- zig
}

-- Heuristic mapping: filetype -> extensions + important config files
local FT_MAP = {
	-- Go (gopls)
	go = { ext = { "go" }, name = { "go.mod", "go.sum", "go.work" } },
	gomod = { name = { "go.mod", "go.sum", "go.work" } },
	gowork = { name = { "go.work" } },

	-- templ (templ), which hands the templates' Go to gopls, so Go changes count too
	templ = { ext = { "templ", "go" }, name = { "go.mod", "go.sum", "go.work" } },

	-- Lua (lua_ls)
	lua = { ext = { "lua" }, name = { ".luarc.json", ".luarc.jsonc" } },

	-- Python (basedpyright, ruff)
	python = {
		ext = { "py", "pyi" },
		name = {
			"pyproject.toml",
			"pyrightconfig.json",
			"requirements.txt",
			"setup.cfg",
			"setup.py",
			"ruff.toml",
			".ruff.toml",
		},
	},

	-- HTML (html)
	html = { ext = { "html", "htm" } },

	-- JSON (jsonls)
	json = { ext = { "json", "jsonc" } },

	-- Rust (rust_analyzer)
	rust = { ext = { "rs" }, name = { "Cargo.toml", "Cargo.lock", "rust-toolchain", "rust-toolchain.toml" } },

	-- SQL (sqls)
	sql = { ext = { "sql" } },

	-- Terraform (terraformls)
	terraform = { ext = { "tf", "tfvars" } },
	["terraform-vars"] = { ext = { "tfvars" } },
	hcl = { ext = { "hcl" } },

	-- Zig (zls)
	zig = { ext = { "zig" }, name = { "build.zig", "build.zig.zon" } },

	-- TypeScript / JavaScript (ts_ls)
	typescript = { ext = { "ts", "tsx", "js", "jsx", "mjs", "cjs" }, name = { "tsconfig.json", "jsconfig.json", "package.json" } },
	typescriptreact = { ext = { "ts", "tsx", "js", "jsx" }, name = { "tsconfig.json", "jsconfig.json" } },
	javascript = { ext = { "ts", "tsx", "js", "jsx", "mjs", "cjs" }, name = { "tsconfig.json", "jsconfig.json", "package.json" } },
	javascriptreact = { ext = { "ts", "tsx", "js", "jsx" }, name = { "tsconfig.json", "jsconfig.json" } },

	-- Svelte (svelte)
	svelte = { ext = { "svelte", "ts", "js" }, name = { "svelte.config.js", "svelte.config.ts", "package.json" } },

	-- Common
	yaml = { ext = { "yml", "yaml" } },
	toml = { ext = { "toml" } },
}

local function set_add(set, items)
	if not items then
		return
	end
	for _, v in ipairs(items) do
		set[v] = true
	end
end

local function is_ignored_dirname(name, ignored_extra)
	if DEFAULT_IGNORED_DIRS[name] then
		return true
	end
	if ignored_extra and ignored_extra[name] then
		return true
	end
	-- Ignore dot-directories by default
	if name:match("^%.") then
		return true
	end
	return false
end

local function should_track_path(path, allow)
	local base = vim.fs.basename(path)
	if allow.name[base] then
		return true
	end
	local ext = path:match("%.([%w_]+)$")
	if ext and allow.ext[ext] then
		return true
	end
	return false
end

local function warn_watch_failed(st, dir, err)
	if st.warned_watch_fail then
		return
	end
	st.warned_watch_fail = true
	vim.schedule(function()
		vim.notify(
			(
				"[lsp-external-watch] Failed to watch %s: %s\n"
				.. "Language servers will miss external changes there. If this is ENOSPC, raise the inotify limit:\n"
				.. "  sudo sysctl -w fs.inotify.max_user_watches=524288"
			):format(dir, err),
			vim.log.levels.WARN
		)
	end)
end

local function warn_no_map_once(client)
	local name = client.name or ("client#" .. tostring(client.id))
	if warned_no_map[name] then
		return
	end
	warned_no_map[name] = true

	local fts = (client.config and client.config.filetypes) or {}
	local ft_str = (#fts > 0) and table.concat(fts, ", ") or "(none)"

	vim.notify(
		(
			"[lsp-external-watch] No FT_MAP entry for %s (filetypes: %s). "
			.. "External-change notifications will be disabled for files not covered by FT_MAP. "
			.. "Add an entry to FT_MAP if you need it."
		):format(name, ft_str),
		vim.log.levels.WARN
	)
end

local function compute_allow_for_client(client)
	local allow = { ext = {}, name = {} }

	local fts = (client.config and client.config.filetypes) or {}
	for _, ft in ipairs(fts) do
		local spec = FT_MAP[ft]
		if spec then
			set_add(allow.ext, spec.ext)
			set_add(allow.name, spec.name)
		end
	end

	if vim.tbl_isempty(allow.ext) and vim.tbl_isempty(allow.name) then
		warn_no_map_once(client)
	end

	return allow
end

-- Record a change, folding it into one already waiting for the same path.
local function mark(st, path, typ)
	local prev = st.changes[path]
	if prev == CREATED and typ == CHANGED then
		typ = CREATED
	elseif prev == DELETED and typ == CREATED then
		typ = CHANGED
	end
	st.changes[path] = typ
end

local function close_handle(entry)
	if entry.handle and not entry.handle:is_closing() then
		entry.handle:close()
	end
	entry.handle = nil
end

-- Drop a directory from the index, reporting every file known below it as deleted.
local function forget_dir(st, dir)
	local entry = st.dirs[dir]
	if not entry then
		return
	end
	st.dirs[dir] = nil
	close_handle(entry)
	for name, kind in pairs(entry.names) do
		local path = vim.fs.joinpath(dir, name)
		if kind == "dir" then
			forget_dir(st, path)
		else
			mark(st, path, DELETED)
		end
	end
end

-- (Re)index one directory and queue its subdirectories. The watch starts before the listing, so nothing
-- created in between is lost. A directory that was replaced has a new inode, hence always a new watch.
-- Reports no files as changed, unless given `since`: then those changed at or after that time (0 for all).
local function scan_dir(st, dir, since)
	local old = st.dirs[dir]
	if old then
		close_handle(old)
	end

	local entry = { names = {} }
	local handle, err, errname = uv.new_fs_event()
	if handle then
		local ok
		-- start() reports failure through its return values, it doesn't throw
		ok, err, errname = handle:start(dir, {}, function(cb_err, filename, events)
			if not cb_err and filename then
				st.on_event(vim.fs.joinpath(dir, filename), events.rename)
			end
		end)
		if ok then
			entry.handle = handle
		else
			handle:close()
		end
	end
	if not entry.handle and errname ~= "ENOENT" and errname ~= "ENOTDIR" then
		warn_watch_failed(st, dir, tostring(err))
	end

	local listing = uv.fs_scandir(dir)
	if not listing then
		close_handle(entry)
		forget_dir(st, dir)
		return
	end
	st.dirs[dir] = entry

	while true do
		local name, typ = uv.fs_scandir_next(listing)
		if not name then
			break
		end
		local path = vim.fs.joinpath(dir, name)
		if not typ or typ == "unknown" then
			typ = (uv.fs_lstat(path) or {}).type
		end
		local was = old and old.names[name]
		if typ == "directory" then
			if not is_ignored_dirname(name, st.ignored_extra) then
				entry.names[name] = "dir"
				st.queue[#st.queue + 1] = { dir = path, since = since }
			end
		elseif typ then
			entry.names[name] = "file"
			if since and was ~= "file" then
				mark(st, path, CREATED)
			elseif since then
				local stat = since > 0 and uv.fs_lstat(path)
				if not stat or stat.ctime.sec >= since then
					mark(st, path, CHANGED)
				end
			end
		end
	end

	for name, was in pairs(old and old.names or {}) do
		if entry.names[name] ~= was then
			local path = vim.fs.joinpath(dir, name)
			if was == "dir" then
				forget_dir(st, path)
			elseif not entry.names[name] then
				mark(st, path, DELETED)
			end
		end
	end
end

-- Compare a path that had events with what the index knows about it.
local function resolve(st, path, renamed)
	local parent = st.dirs[vim.fs.dirname(path)]
	if not parent then
		return
	end
	local name = vim.fs.basename(path)
	local was = parent.names[name]
	local stat = uv.fs_lstat(path)

	if stat and stat.type == "directory" then
		if is_ignored_dirname(name, st.ignored_extra) then
			return
		end
		if was == "file" then
			mark(st, path, DELETED)
		end
		parent.names[name] = "dir"
		if renamed or was ~= "dir" then
			st.queue[#st.queue + 1] = { dir = path, since = 0 }
		end
		return
	end

	if was == "dir" then
		forget_dir(st, path)
	end
	parent.names[name] = stat and "file" or nil
	if stat then
		mark(st, path, was == "file" and CHANGED or CREATED)
	elseif was == "file" then
		mark(st, path, DELETED)
	end
end

-- A buffer whose file is gone stays open in the server, which keeps using its old content over what's on disk
-- (e.g. gopls reports everything in a renamed file as redeclared), even across a server restart. Detach such
-- buffers, unless they have unsaved edits, and attach them again if the file comes back.
local function sync_orphans(changes)
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		local typ = vim.api.nvim_buf_is_loaded(bufnr) and changes[vim.api.nvim_buf_get_name(bufnr)]
		if typ == DELETED and not vim.bo[bufnr].modified then
			for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr })) do
				orphans[bufnr] = orphans[bufnr] or {}
				orphans[bufnr][client.name] = true
				vim.lsp.buf_detach_client(bufnr, client.id)
			end
		elseif typ and typ ~= DELETED and orphans[bufnr] then
			local names = orphans[bufnr]
			orphans[bufnr] = nil
			local path = vim.api.nvim_buf_get_name(bufnr)
			for _, client in ipairs(vim.lsp.get_clients()) do
				local root = client.config.root_dir
				if names[client.name] and (not root or vim.fs.relpath(root, path)) then
					vim.lsp.buf_attach_client(bufnr, client.id)
				end
			end
		end
	end
end

local function stop_root(root_dir)
	local st = roots[root_dir]
	if not st then
		return
	end
	roots[root_dir] = nil
	st.stopped = true
	st.timer:close()
	st.catch_up_timer:close()
	for _, entry in pairs(st.dirs) do
		close_handle(entry)
	end
end

-- Forget clients that are gone, and stop watching roots that have none left.
local function prune()
	for root_dir, st in pairs(roots) do
		for client_id in pairs(st.clients) do
			if not vim.lsp.get_client_by_id(client_id) then
				st.clients[client_id] = nil
			end
		end
		if vim.tbl_isempty(st.clients) then
			stop_root(root_dir)
		end
	end
end

-- Called from the worker coroutine between units of work: pauses it once its time slice is used up.
local function breathe(st)
	if uv.hrtime() - st.slice_started > SLICE_NS then
		coroutine.yield()
	end
end

local function deliver(st)
	local changes = st.changes
	st.changes = {}
	if vim.tbl_isempty(changes) then
		return
	end

	-- Reload buffers first: servers trust an open buffer over the file. This throws for deleted files (E211).
	pcall(vim.cmd.checktime)
	sync_orphans(changes)

	local events = {} -- client id -> lsp.FileEvent[]
	for path, typ in pairs(changes) do
		local event
		for client_id, allow in pairs(st.clients) do
			if should_track_path(path, allow) then
				event = event or { uri = vim.uri_from_fname(path), type = typ }
				events[client_id] = events[client_id] or {}
				table.insert(events[client_id], event)
			end
		end
		breathe(st)
	end

	for client_id, client_events in pairs(events) do
		local client = vim.lsp.get_client_by_id(client_id)
		if client then
			-- Don't gate this on client:supports_method(): that's only true once the server has registered
			-- watchers, which Neovim tells servers not to do on Linux.
			client:notify("workspace/didChangeWatchedFiles", { changes = client_events })
		end
	end
	prune()
end

-- Work through the queue, then send what was found.
local function work(st)
	while #st.queue > 0 or not vim.tbl_isempty(st.changes) do
		while #st.queue > 0 do
			local item = table.remove(st.queue)
			if item.dir then
				scan_dir(st, item.dir, item.since)
			else
				resolve(st, item.path, item.renamed)
			end
			breathe(st)
		end
		deliver(st)
	end
end

local function resume_worker(st)
	if st.stopped then
		return
	end
	st.slice_started = uv.hrtime()
	local ok, err = coroutine.resume(st.worker, st)
	if ok and coroutine.status(st.worker) == "suspended" then
		vim.defer_fn(function()
			resume_worker(st)
		end, 1)
		return
	end
	st.worker = nil
	if not ok then
		error(err, 0)
	end
end

local function start_worker(st)
	if not st.worker then
		st.worker = coroutine.create(work)
		resume_worker(st)
	end
end

local function start_root(root_dir, debounce_ms, ignored_extra)
	local st = {
		clients = {}, -- client id -> allow-list
		dirs = {}, -- dir -> { handle, names = { [name] = "file" | "dir" } }
		queue = {}, -- { dir, since } to scan, or { path, renamed } to resolve
		pending = {}, -- path with events -> whether any was a create/delete/move
		events = 0, -- number of events since the last flush
		changes = {}, -- path -> lsp.FileChangeType, waiting to be sent
		ignored_extra = ignored_extra,
		timer = assert(uv.new_timer()),
		catch_up_timer = assert(uv.new_timer()),
	}
	roots[root_dir] = st

	local catch_up = vim.schedule_wrap(function()
		if st.stopped then
			return
		end
		st.queue[#st.queue + 1] = { dir = root_dir, since = st.burst_since }
		st.burst_since = nil
		start_worker(st)
	end)

	local flush = vim.schedule_wrap(function()
		if st.stopped then
			return
		end
		if st.events >= BURST_EVENTS then
			st.burst_since = st.burst_since or os.time() - 5
			st.catch_up_timer:start(1000, 0, catch_up) -- restarted until the burst is over
		end
		st.events = 0
		local pending = st.pending
		st.pending = {}
		for path, renamed in pairs(pending) do
			st.queue[#st.queue + 1] = { path = path, renamed = renamed }
		end
		start_worker(st)
	end)

	st.on_event = function(path, renamed)
		if st.stopped then
			return
		end
		st.events = st.events + 1
		st.pending[path] = st.pending[path] or renamed or false
		-- Not restarted on every event, or a steady stream of changes would postpone the flush forever
		if not st.timer:is_active() then
			st.timer:start(debounce_ms, 0, flush)
		end
	end

	st.queue[1] = { dir = root_dir }
	start_worker(st)
	return st
end

function M.setup(opts)
	opts = opts or {}

	if vim.fn.has("linux") ~= 1 then
		return
	end

	local debounce_ms = opts.debounce_ms or 200
	local ignored_extra = opts.ignored_dirs or {} -- map: dirname -> true

	local group = vim.api.nvim_create_augroup("LspExternalWatchLinux", { clear = true })

	vim.api.nvim_create_autocmd("LspAttach", {
		group = group,
		callback = function(ev)
			local client = vim.lsp.get_client_by_id(ev.data.client_id)
			local root_dir = client and client.config.root_dir
			if not client or not root_dir or root_dir == "" then
				return
			end
			-- Neovim is already watching for this client
			if vim.tbl_get(client.capabilities, "workspace", "didChangeWatchedFiles", "dynamicRegistration") then
				return
			end

			root_dir = vim.fs.normalize(root_dir)
			local st = roots[root_dir]
			if st and st.clients[client.id] then
				return
			end

			local allow = compute_allow_for_client(client)
			if vim.tbl_isempty(allow.ext) and vim.tbl_isempty(allow.name) then
				return
			end
			st = st or start_root(root_dir, debounce_ms, ignored_extra)
			st.clients[client.id] = allow
		end,
	})

	-- LspDetach fires for every buffer that closes, not just when the client exits, and a client without
	-- buffers still needs to hear about changes. So look at which clients are left once this one settled.
	vim.api.nvim_create_autocmd("LspDetach", {
		group = group,
		callback = function()
			vim.defer_fn(prune, 1000)
		end,
	})

	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		callback = function(ev)
			orphans[ev.buf] = nil
		end,
	})

	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		callback = function()
			for root_dir in pairs(roots) do
				stop_root(root_dir)
			end
		end,
	})
end

return M

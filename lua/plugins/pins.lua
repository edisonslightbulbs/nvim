local M = {}
local uv = vim.uv
local windows = vim.fn.has("win32") == 1
local command_timeout = 120000
local manager_url = "https://github.com/folke/lazy.nvim.git"
local data = vim.fn.stdpath("data")
local root = vim.fs.joinpath(data, "lazy")
local state = vim.fs.joinpath(vim.fn.stdpath("state"), "lazy")
local authored_lock = vim.fs.joinpath(vim.fn.stdpath("config"), "lazy-lock.json")
local setup_lock = vim.fs.joinpath(data, ".lazy-setup")
local luasnip_build_receipt = vim.fs.joinpath(data, "lazy-builds", "LuaSnip")
local uncertain_command = false
local native_error
local native_lease
local authored = {}

local function stat(path)
	local entry, err, code = uv.fs_lstat(path)
	if entry or code == "ENOENT" then
		return entry
	end
	error(("Could not inspect %s: %s"):format(path, err or code))
end

function M.lock_error()
	local entry, err, code = uv.fs_lstat(setup_lock)
	if entry or code ~= "ENOENT" then
		return "Plugin checkout lock is unavailable: "
			.. setup_lock
			.. ". "
			.. (
				entry and "Allow the active writer to settle; inspect a retained lock before recovery."
				or tostring(err)
			)
	end
end

local function release_setup_lock(owned)
	local current = uv.fs_lstat(setup_lock)
	if
		not owned
		or not current
		or current.type ~= "directory"
		or owned.dev ~= current.dev
		or owned.ino ~= current.ino
	then
		return nil, "lock ownership changed"
	end
	return uv.fs_rmdir(setup_lock)
end

local function run(path, argv, allow_failure)
	local result = vim.system(argv, { cwd = path, text = true, timeout = command_timeout }):wait(command_timeout)
	if result and result.code == 0 then
		return (result.stdout or ""):gsub("%s+$", "")
	end
	if not result or result.code == 124 or result.signal ~= 0 then
		uncertain_command = true
		error(("%s may still have active descendants in %s"):format(argv[1], path))
	end
	if allow_failure then
		return nil
	end
	error(("%s failed in %s (exit %d): %s"):format(argv[1], path, result.code, vim.trim(result.stderr or "")))
end

local function git(path, args, allow_failure)
	local argv = windows and { "git", "-c", "core.longpaths=true" } or { "git" }
	return run(path, vim.list_extend(argv, args), allow_failure)
end

local function read_pins(path)
	local lines = vim.fn.readfile(path, "b")
	local pins = vim.json.decode(table.concat(lines, "\n"))
	assert(type(pins) == "table", "Invalid plugin lock: " .. path)
	for name, pin in pairs(pins) do
		assert(
			type(name) == "string"
				and type(pin) == "table"
				and type(pin.commit) == "string"
				and #pin.commit == 40
				and pin.commit:match("^%x+$")
				and type(pin.branch) == "string"
				and pin.branch ~= "",
			"Invalid plugin pin in " .. path .. ": " .. tostring(name)
		)
	end
	return pins, lines
end

local function normalized_origin(value)
	return value:gsub("/+$", ""):gsub("%.git$", "")
end

local jsregexp_outputs = {
	["cutils.o"] = true,
	["jsregexp.o"] = true,
	["libregexp.o"] = true,
	["libunicode.o"] = true,
	["jsregexp.so"] = true,
}

local function is_luasnip_build_output(path, line)
	-- Git may leave ignored build outputs behind when changing submodule versions.
	local relative, filename = line:match("^%?%? (deps/jsregexp%d*/([%w]+%.[%w]+))$")
	if not jsregexp_outputs[filename] then
		return false
	end
	local entry = stat(vim.fs.joinpath(path, relative))
	return entry and entry.type == "file"
end

local function verify_checkout(path, url)
	local entry = stat(path)
	assert(
		entry and entry.type == "directory" and not stat(path .. ".cloning"),
		"Inspect the preserved plugin path or incomplete clone: " .. path
	)
	local repo = git(path, { "rev-parse", "--show-toplevel" })
	assert(uv.fs_realpath(repo) == uv.fs_realpath(path), "Expected a distinct plugin checkout at " .. path)
	local origin = git(path, { "config", "--local", "--get", "remote.origin.url" })
	assert(
		normalized_origin(origin) == normalized_origin(url),
		"Plugin origin differs from the configuration. Inspect the preserved checkout at " .. path
	)
	local status = git(path, { "status", "--porcelain", "--untracked-files=all", "--ignore-submodules=none" })
	for _, line in ipairs(vim.split(status, "\n", { plain = true, trimempty = true })) do
		local generated = line == "?? doc/tags"
			or (url == "https://github.com/L3MON4D3/LuaSnip.git" and is_luasnip_build_output(path, line))
			or (
				url == "https://github.com/nvim-treesitter/nvim-treesitter.git"
				and (line:match("^%?%? parser/[%w_]+%.so$") or line:match("^%?%? parser%-info/[%w_]+%.revision$"))
			)
		assert(generated, "Plugin checkout has local changes. Inspect the preserved checkout at " .. path)
	end
	return origin
end

local function set_revision(path, pin, submodules)
	if not git(path, { "cat-file", "-e", pin.commit .. "^{commit}" }, true) then
		git(path, { "fetch", "--no-tags", "origin", pin.commit })
	end
	local args = { "checkout", "--detach", "--no-overwrite-ignore" }
	if submodules then
		table.insert(args, "--recurse-submodules")
	end
	table.insert(args, pin.commit)
	git(path, args)
	if submodules then
		git(path, { "submodule", "update", "--init", "--recursive" })
	end
	assert(git(path, { "rev-parse", "HEAD" }) == pin.commit, "Plugin did not reach its pin: " .. path)
end

local function read_ref(path)
	local entry = stat(path)
	if entry and entry.type == "file" and entry.size <= 256 then
		local lines = vim.fn.readfile(path, "", 2)
		if #lines == 1 then
			return lines[1]
		end
	end
end

local function at_pinned_head(path, pin)
	local git_dir = vim.fs.joinpath(path, ".git")
	local entry = stat(git_dir)
	if not entry or entry.type ~= "directory" then
		return false
	end
	for _, directory in ipairs({ "objects", "refs" }) do
		local metadata = stat(vim.fs.joinpath(git_dir, directory))
		if not metadata or metadata.type ~= "directory" then
			return false
		end
	end
	local head = read_ref(vim.fs.joinpath(git_dir, "HEAD"))
	if head == pin.commit then
		return true
	end
	-- The authored branches use simple names. Git handles other ref layouts.
	if pin.branch:match("^[%w_%-][%w_.%-]*$") and head == "ref: refs/heads/" .. pin.branch then
		return read_ref(vim.fs.joinpath(git_dir, "refs", "heads", pin.branch)) == pin.commit
	end
	return false
end

local function prepare_checkout(name, spec, pin, offline, provision)
	local path = vim.fs.joinpath(root, name)
	assert(not stat(path .. ".cloning"), "Inspect the preserved partial clone at " .. path)
	local entry = stat(path)
	if entry then
		-- Full worktree checks precede provisioning and Lazy operations that can write.
		if not provision and entry.type == "directory" and at_pinned_head(path, pin) then
			return path
		end
		verify_checkout(path, spec.url)
		if git(path, { "rev-parse", "HEAD" }) == pin.commit then
			return path
		end
		assert(not offline, "Plugin differs from its pin in the provisioned profile: " .. path)
		set_revision(path, pin, spec.submodules)
		return path
	end

	assert(not offline, "Plugin missing in the provisioned profile: " .. path)
	local staging = assert(uv.fs_mkdtemp(vim.fs.joinpath(data, "plugin-stage-XXXXXX")))
	local ok, err = pcall(function()
		local args = {
			"clone",
			"--no-checkout",
			"--filter=blob:none",
			"--origin",
			"origin",
			"-c",
			"core.autocrlf=false",
		}
		if windows then
			vim.list_extend(args, { "-c", "core.longpaths=true" })
		end
		vim.list_extend(args, { spec.url, staging })
		git(data, args)
		-- Check out the selected commit before this directory can enter a Lazy scan.
		set_revision(staging, pin, spec.submodules)
		verify_checkout(staging, spec.url)
		assert(not stat(path), "The plugin path appeared during acquisition: " .. path)
		assert(uv.fs_rename(staging, path))
	end)
	if not ok then
		error(("%s\nPlugin staging was preserved at %s. Retry uses a new staging directory."):format(err, staging))
	end
	return path
end

local function authored_sources(specs, sources)
	for _, spec in ipairs(specs) do
		local properties = type(spec) == "table" and spec or {}
		local source = properties[1] or spec
		if type(source) == "string" then
			local name = properties.name or source:match("/([^/]+)$")
			if name then
				local entry = {
					url = ("https://github.com/%s.git"):format(source),
					submodules = properties.submodules ~= false,
					build = properties.build,
				}
				local previous = sources[name]
				assert(not previous or previous.url == entry.url, "Conflicting authored origins for " .. name)
				sources[name] = vim.tbl_extend("force", previous or {}, entry)
			end
		end
		if properties.dependencies then
			authored_sources(
				type(properties.dependencies) == "table" and properties.dependencies or { properties.dependencies },
				sources
			)
		end
	end
end

local function luasnip_artifacts(path)
	local installed = vim.fs.joinpath(path, "lua", "luasnip-jsregexp.lua")
	local source = vim.fs.joinpath(path, "deps", "jsregexp", "jsregexp.lua")
	return vim.fn.filereadable(installed) == 1
		and vim.fn.filereadable(source) == 1
		and vim.fn.filereadable(vim.fs.joinpath(path, "deps", "luasnip-jsregexp.so")) == 1
		and vim.deep_equal(vim.fn.readfile(installed, "b"), vim.fn.readfile(source, "b"))
end

function M.build_luasnip(plugin)
	local revision = git(plugin.dir, { "rev-parse", "HEAD" })
	local argv = { "make", "PROJECT_ROOT=.", "CFLAGS=-I../lua51_include -O2 -fPIC", "install_jsregexp" }
	if windows then
		local bin = vim.fs.dirname(vim.fs.normalize(assert(uv.fs_realpath(vim.v.progpath))))
		assert(stat(vim.fs.joinpath(bin, "lua51.dll")), "LuaSnip requires Neovim's lua51.dll in " .. bin)
		vim.list_extend(argv, { "-B", "CC=gcc", "NEOVIM_BIN_PATH=" .. bin })
	end
	vim.fn.mkdir(vim.fs.dirname(luasnip_build_receipt), "p")
	-- Invalidate the previous receipt before replacing its artifacts.
	assert(
		vim.fn.writefile({ "incomplete" }, luasnip_build_receipt) == 0,
		"Could not invalidate LuaSnip's build receipt"
	)
	-- Both bundled Makefiles build from deps/jsregexp* and take CFLAGS.
	-- Relative paths avoid the unquoted absolute include path in the parent Makefile.
	run(plugin.dir, argv)
	assert(luasnip_artifacts(plugin.dir), "LuaSnip's regex build did not produce the expected artifacts")
	assert(git(plugin.dir, { "rev-parse", "HEAD" }) == revision, "LuaSnip's checkout changed during its regex build")
	assert(
		vim.fn.writefile({ revision }, luasnip_build_receipt) == 0,
		"Could not record LuaSnip's completed regex build"
	)
end

local function prepare_build(name, spec, path, pin, offline)
	if not spec.build then
		return
	end
	assert(spec.build == M.build_luasnip, "Add a pinned preparation path for " .. name .. "'s build")
	local recorded
	if vim.fn.filereadable(luasnip_build_receipt) == 1 then
		recorded = vim.fn.readfile(luasnip_build_receipt)[1] or ""
	end
	if offline then
		assert(luasnip_artifacts(path), "LuaSnip's regex artifacts are missing or stale in the provisioned profile")
		assert(not recorded or recorded == pin.commit, "LuaSnip's regex build does not match the provisioned checkout")
		return
	end
	if recorded == pin.commit and luasnip_artifacts(path) then
		return
	end
	verify_checkout(path, spec.url)
	spec.build({ name = name, dir = path })
end

function M.allow_native(event)
	local owned
	local ok, err = pcall(function()
		assert(vim.env.NEOVIM_NO_PROVISION ~= "1", "Plugin mutations are disabled in this provisioned profile.")
		assert(
			event ~= "LazySyncPre" and event ~= "LazyCleanPre",
			"Use :Lazy update to propose pin updates. Inspect unused checkouts before cleaning them separately."
		)
		local acquired, lock_error = uv.fs_mkdir(setup_lock, 448)
		assert(acquired, ("Could not acquire plugin setup lock %s: %s"):format(setup_lock, tostring(lock_error)))
		owned = uv.fs_lstat(setup_lock)
		assert(owned, "Could not identify plugin setup lock " .. setup_lock)
		local parser_error = require("plugins.treesitter").lock_error()
		assert(not parser_error, parser_error)
		for _, plugin in pairs(require("lazy.core.config").plugins) do
			if plugin.url and not plugin._.is_local then
				if plugin._.installed then
					local origin = verify_checkout(plugin.dir, plugin.url)
					-- Lazy compares origin strings literally before its destructive reclone branch.
					assert(
						origin == plugin.url,
						"Native Lazy operations require the exact origin string at " .. plugin.dir
					)
				else
					assert(
						not stat(plugin.dir) and not stat(plugin.dir .. ".cloning"),
						"Inspect the preserved incomplete or custom checkout at " .. plugin.dir
					)
					local spec = authored[plugin.name]
					assert(
						not spec or spec.url ~= plugin.url,
						"Restart Neovim to acquire the authored pin for " .. plugin.name
					)
				end
			end
		end
	end)
	if ok then
		native_lease = { owned = owned, event = event:sub(1, -4) }
	elseif owned and not uncertain_command then
		local released, release_error = release_setup_lock(owned)
		if not released then
			err = tostring(err) .. "\nPlugin setup lock retained: " .. tostring(release_error)
		end
	end
	native_error = not ok and tostring(err) or nil
	return ok
end

function M.native_error()
	return native_error
end

local function complete_native(event)
	if native_lease and native_lease.event == event and not uncertain_command then
		local released, err = release_setup_lock(native_lease.owned)
		native_lease = nil
		if not released then
			vim.notify("Plugin setup lock retained: " .. tostring(err), vim.log.levels.WARN)
		end
	end
end

local function export_pins(runtime_lock, authored, sources)
	assert(not native_lease, "Wait for the native Lazy operation to finish before exporting pins")
	local installed = read_pins(runtime_lock)
	local plugins = require("lazy.core.config").plugins
	local names = vim.tbl_keys(authored)
	table.sort(names)
	local lines = { "{" }
	for index, name in ipairs(names) do
		local plugin, source = plugins[name], sources[name]
		local from_authored_origin = plugin and source and not plugin._.is_local and plugin.url == source.url
		local pin = (from_authored_origin and installed[name]) or authored[name]
		if name == "lazy.nvim" and installed[name] then
			pin = installed[name]
		end
		lines[#lines + 1] = ('  %s: {"branch": %s, "commit": %s}%s'):format(
			vim.json.encode(name),
			vim.json.encode(pin.branch),
			vim.json.encode(pin.commit),
			index < #names and "," or ""
		)
	end
	vim.list_extend(lines, { "}", "" })
	local directory = assert(uv.fs_mkdtemp(vim.fs.joinpath(state, "candidate-XXXXXX")))
	local candidate = vim.fs.joinpath(directory, "lazy-lock.json")
	assert(vim.fn.writefile(lines, candidate, "b") == 0, "Could not write " .. candidate)
	vim.notify("Plugin pin candidate: " .. candidate)
end

function M.setup(specs, options)
	local offline = vim.env.NEOVIM_NO_PROVISION == "1"
	local provision = vim.env.NEOVIM_EXPLICIT_PROVISION == "1"
	local pins, lines = read_pins(authored_lock)
	local sources = { ["lazy.nvim"] = { url = manager_url } }
	authored_sources(specs, sources)
	authored = sources
	for name in pairs(sources) do
		assert(pins[name], "Add an authored pin for " .. name)
	end
	vim.fn.mkdir(root, "p")
	vim.fn.mkdir(state, "p")
	local acquired, lock_error = uv.fs_mkdir(setup_lock, 448)
	assert(acquired, ("Could not acquire plugin setup lock %s: %s"):format(setup_lock, lock_error or "unknown error"))
	local owned = uv.fs_lstat(setup_lock)

	local ok, err = xpcall(function()
		local parser_error = require("plugins.treesitter").lock_error()
		assert(not parser_error, parser_error)
		if windows then
			require("plugins.windows_tools").setup(provision and not offline and run or nil, offline)
		end
		local names = vim.tbl_keys(sources)
		table.sort(names)
		for _, name in ipairs(names) do
			local spec, pin = sources[name], pins[name]
			local path = prepare_checkout(name, spec, pin, offline, provision)
			prepare_build(name, spec, path, pin, offline)
		end
		vim.opt.rtp:prepend(vim.fs.joinpath(root, "lazy.nvim"))
		local session = assert(uv.fs_mkdtemp(vim.fs.joinpath(state, "session-XXXXXX")))
		local runtime_lock = vim.fs.joinpath(session, "lazy-lock.json")
		local package_cache = vim.fs.joinpath(session, "pkg-cache.lua")
		assert(vim.fn.writefile(lines, runtime_lock, "b") == 0, "Could not initialize the runtime plugin lock")
		vim.api.nvim_create_autocmd("VimLeavePre", {
			once = true,
			callback = function()
				uv.fs_unlink(runtime_lock)
				uv.fs_unlink(package_cache)
				uv.fs_rmdir(session)
			end,
		})
		vim.api.nvim_create_user_command("ExportPluginPins", function()
			export_pins(runtime_lock, pins, sources)
		end, { desc = "Export this session's authored plugin pins to local state for review" })
		vim.api.nvim_create_autocmd("User", {
			group = vim.api.nvim_create_augroup("PinnedLazyOperations", { clear = true }),
			pattern = {
				"LazyInstallPre",
				"LazyUpdatePre",
				"LazyRestorePre",
				"LazyBuildPre",
				"LazySyncPre",
				"LazyCleanPre",
			},
			command = "if !v:lua.require'plugins.pins'.allow_native(expand('<amatch>'))"
				.. " | throw v:lua.require'plugins.pins'.native_error() | endif",
		})
		vim.api.nvim_create_autocmd("User", {
			group = "PinnedLazyOperations",
			pattern = { "LazyInstall", "LazyUpdate", "LazyRestore", "LazyBuild" },
			callback = function(event)
				complete_native(event.match)
			end,
		})

		options.root = root
		options.lockfile = runtime_lock
		if provision then
			options.local_spec = false
		end
		-- Rebuild package specs from the pinned checkouts, not an earlier upgrade candidate.
		options.pkg = { cache = package_cache }
		options.install = { missing = false }
		specs[#specs + 1] = { "folke/lazy.nvim", pin = true } -- Do not replace the running manager during a plugin upgrade.
		require("lazy").setup(specs, options)
	end, debug.traceback)
	if uncertain_command then
		error(("%s\nVerify any plugin writers have settled before recovering %s."):format(err or "", setup_lock), 0)
	end
	local unlocked, unlock_error = release_setup_lock(owned)
	assert(unlocked, "Could not release plugin setup lock: " .. tostring(unlock_error))
	if not ok then
		error(err, 0)
	end
end

return M

local M = {}
local languages = {
	"c",
	"cpp",
	"bash",
	"cmake",
	"lua",
	"make",
	"python",
	"vim",
	"yaml",
	"json",
	"markdown",
	"markdown_inline",
	"vimdoc",
	"query",
}
local install_lock = vim.fs.joinpath(vim.fn.stdpath("data"), ".nvim-treesitter-install")
local manual_commands = {
	"TSInstall",
	"TSInstallSync",
	"TSInstallFromGrammar",
	"TSUpdate",
	"TSUpdateSync",
	"TSUninstall",
}
local wrapped = {}

local function configure()
	require("nvim-treesitter.configs").setup({
		-- All configuration-owned parser writes go through the package refresh.
		ensure_installed = {},
		auto_install = false,
		highlight = {
			enable = true,
			disable = {},
			additional_vim_regex_highlighting = false,
		},
	})
	vim.opt.foldmethod = "expr"
	vim.opt.foldexpr = "nvim_treesitter#foldexpr()"
end

local function inventory(plugin_root, include_installed)
	local configs = require("nvim-treesitter.configs")
	local parser_root = assert(configs.get_parser_install_dir())
	local receipt_root = assert(configs.get_parser_info_dir())
	local parsers = require("nvim-treesitter.parsers").get_parser_configs()
	local lock_path = vim.fs.joinpath(plugin_root, "lockfile.json")
	local pins = vim.json.decode(table.concat(vim.fn.readfile(lock_path), "\n"))
	local names = vim.deepcopy(languages)
	local function revision(lang)
		return parsers[lang].install_info.revision or (pins[lang] or {}).revision
	end
	local function installed(lang)
		return vim.fn.filereadable(vim.fs.joinpath(parser_root, lang .. ".so")) == 1
	end
	if include_installed then
		for _, lang in ipairs(require("nvim-treesitter.info").installed_parsers()) do
			if installed(lang) and revision(lang) and not vim.tbl_contains(names, lang) then
				table.insert(names, lang)
			end
		end
	end
	return names,
		function()
			return vim.tbl_filter(function(lang)
				local pin = assert(revision(lang), "No Tree-sitter parser revision for " .. lang)
				local receipt = vim.fs.joinpath(receipt_root, lang .. ".revision")
				return not installed(lang) or vim.fn.filereadable(receipt) ~= 1 or vim.fn.readfile(receipt)[1] ~= pin
			end, names)
		end
end

local function check_parsers(names)
	local directory = assert(require("nvim-treesitter.configs").get_parser_install_dir())
	return vim.tbl_filter(function(lang)
		local path = vim.fs.joinpath(directory, lang .. ".so")
		local ok, loaded = pcall(vim.treesitter.language.add, lang, { path = path })
		return not ok or not loaded
	end, names)
end

local function native_counters(installer)
	-- The pinned installer exposes no completion callback. Its iterator keeps
	-- these counters across the full native process chain, including callbacks.
	local counters = {}
	local index = 1
	while true do
		local name = debug.getupvalue(installer.iter_cmd, index)
		if not name then
			break
		end
		counters[name] = index
		index = index + 1
	end
	assert(
		counters.started_commands and counters.finished_commands and counters.failed_commands,
		"Tree-sitter's native completion counters are unavailable"
	)
	return function()
		local _, started = debug.getupvalue(installer.iter_cmd, counters.started_commands)
		local _, finished = debug.getupvalue(installer.iter_cmd, counters.finished_commands)
		local _, failed = debug.getupvalue(installer.iter_cmd, counters.failed_commands)
		return started ~= finished, failed
	end
end

local function install(root, installer, counters)
	local names, pending = inventory(root, vim.env.NVIM_PARSER_INCLUDE_INSTALLED == "1")
	local function settle()
		-- The parent owns the deadline and retains the lease if it must stop us.
		while counters() do
			vim.wait(100, function()
				return not counters()
			end, 20)
		end
		local _, failed = counters()
		assert(failed == 0, "Tree-sitter reported a failed native command")
	end
	local missing = pending()
	if #missing > 0 then
		installer.update({})(unpack(missing))
		settle()
	end
	local invalid = check_parsers(names)
	local repaired = #invalid > 0
	if repaired then
		-- An update skips matching receipts even if the native binary is broken.
		installer.commands.TSInstall["run!"](unpack(invalid))
		settle()
	end
	local remaining = pending()
	assert(#remaining == 0, "Missing Tree-sitter artifacts or revisions: " .. table.concat(remaining, ", "))
	invalid = check_parsers(invalid)
	assert(#invalid == 0, "Tree-sitter could not load repaired parsers: " .. table.concat(invalid, ", "))
	return #missing > 0 or repaired
end

function M.worker()
	local counters
	local ok, updated_or_error = xpcall(function()
		assert(vim.env.NEOVIM_NO_PROVISION ~= "1", "Parser mutation is disabled in this provisioned profile")
		local root = assert(vim.env.NVIM_PARSER_PLUGIN_ROOT, "Missing parser plugin root")
		vim.opt.rtp:prepend(root)
		configure()
		local installer = require("nvim-treesitter.install")
		counters = native_counters(installer)
		return install(root, installer, counters)
	end, debug.traceback)
	if not ok then
		if counters and counters() then
			vim.api.nvim_err_writeln(tostring(updated_or_error))
			vim.cmd("cquit 43")
			return
		end
		-- Only this acknowledged failure authorizes the parent to release the lock.
		io.stdout:write("parser-refresh-failed\n")
		io.stdout:flush()
		vim.api.nvim_err_writeln(tostring(updated_or_error))
		vim.cmd("cquit 42")
		return
	end
	io.stdout:write(updated_or_error and "parser-refresh-updated\n" or "parser-refresh-ready\n")
	io.stdout:flush()
	vim.cmd("qa!")
end

function M.lock_error()
	local entry, err, code = vim.uv.fs_lstat(install_lock)
	if entry or code ~= "ENOENT" then
		return "Tree-sitter install lock is unavailable: "
			.. install_lock
			.. ". "
			.. (
				entry and "Allow the active writer to settle; inspect a retained lock before recovery." or tostring(err)
			)
	end
end

local function acquire()
	local checkout_guard = require("plugins.pins")
	local acquired, err = vim.uv.fs_mkdir(install_lock, 448)
	assert(acquired, ("Could not acquire parser install lock %s: %s"):format(install_lock, err or "unknown error"))
	local owned = vim.uv.fs_lstat(install_lock)
	local function release()
		local current = vim.uv.fs_lstat(install_lock)
		if
			not owned
			or not current
			or current.type ~= "directory"
			or owned.dev ~= current.dev
			or owned.ino ~= current.ino
		then
			return nil, "lock ownership changed"
		end
		return vim.uv.fs_rmdir(install_lock)
	end
	local checkout_error = checkout_guard.lock_error()
	if checkout_error then
		local released, release_error = release()
		if not released then
			checkout_error = checkout_error .. "\nParser lock retained: " .. tostring(release_error)
		end
		error(checkout_error, 0)
	end
	return release
end

function M.refresh(budget_ms, callback, include_installed)
	assert(vim.env.NEOVIM_NO_PROVISION ~= "1", "Parser mutation is disabled in this provisioned profile")
	local root = assert(require("lazy.core.config").plugins["nvim-treesitter"]).dir
	local script = vim.fs.joinpath(vim.fn.stdpath("config"), "lua", "plugins", "treesitter.lua")
	local command = [[lua assert(loadfile(vim.env.NVIM_PARSER_INSTALLER))().worker()]]
	local release = acquire()
	local expired, finished = false, false
	local ok, process = pcall(
		vim.system,
		{ vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-n", "-c", command },
		{
			text = true,
			env = {
				NVIM_PARSER_PLUGIN_ROOT = root,
				NVIM_PARSER_INSTALLER = script,
				NVIM_PARSER_INCLUDE_INSTALLED = include_installed and "1" or "0",
			},
		},
		vim.schedule_wrap(function(result)
			finished = true
			local output = vim.trim(result.stdout or "")
			local updated = output:match("parser%-refresh%-updated$") ~= nil
			local ready = updated or output:match("parser%-refresh%-ready$") ~= nil
			local acknowledged_failure = output:match("parser%-refresh%-failed$") ~= nil and result.code == 42
			if expired or result.signal ~= 0 or not (acknowledged_failure or result.code == 0 and ready) then
				callback(
					false,
					"Tree-sitter outcome unknown. Verify child processes have settled before recovering "
						.. install_lock
						.. ". "
						.. vim.trim(result.stderr or "")
				)
				return
			end
			local released, release_error = release()
			if not released then
				callback(
					false,
					"Could not release parser install lock " .. install_lock .. ": " .. tostring(release_error)
				)
				return
			end
			if ready then
				callback(true, updated)
				return
			end
			callback(false, "Tree-sitter: " .. vim.trim((result.stderr or "") .. "\n" .. output))
		end)
	)
	if not ok then
		local released, release_error = release()
		if released then
			callback(false, "Tree-sitter could not start: " .. tostring(process))
		else
			callback(
				false,
				"Tree-sitter could not start and could not release "
					.. install_lock
					.. ": "
					.. tostring(process)
					.. "; "
					.. tostring(release_error)
			)
		end
		return
	end
	vim.defer_fn(function()
		if not finished then
			expired = true
			if not process:is_closing() then
				pcall(process.kill, process, 9)
			end
		end
	end, budget_ms)
end

local function manual(installer, run)
	return function(...)
		if vim.env.NEOVIM_NO_PROVISION == "1" then
			vim.notify("Parser mutation is disabled in this provisioned profile.", vim.log.levels.WARN)
			return
		end
		local counters = native_counters(installer)
		local ok, release = pcall(acquire)
		if not ok then
			vim.notify(tostring(release), vim.log.levels.WARN)
			return
		end
		local function finish()
			if counters() then
				vim.defer_fn(finish, 100)
				return
			end
			local released, err = release()
			if not released then
				vim.notify(
					"Could not release parser install lock " .. install_lock .. ": " .. tostring(err),
					vim.log.levels.WARN
				)
			end
		end
		local ran, err = pcall(run, ...)
		finish()
		if not ran then
			error(err, 0)
		end
	end
end

function M.setup()
	configure()
	local installer = require("nvim-treesitter.install")
	for _, name in ipairs(manual_commands) do
		local command = assert(installer.commands[name], "Missing native Tree-sitter command: " .. name)
		if wrapped[name] ~= command then
			command.run = manual(installer, command.run)
			if command["run!"] then
				command["run!"] = manual(installer, command["run!"])
			end
			wrapped[name] = command
		end
	end
end

return M

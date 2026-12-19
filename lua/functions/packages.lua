local managed_tools = require("functions.package_requirements").mason_formatters
local active
local budget_ms = 300000
local mason_stamp = vim.fs.joinpath(vim.fn.stdpath("state"), "mason-formatter-refresh")
local packages = {}
_G.config.packages = packages

local function clock_ms()
	return math.floor(vim.uv.hrtime() / 1000000)
end

local function formatter_error(name, registry, root)
	if not registry.is_installed(name) then
		return name .. ": Mason did not retain the installation."
	end
	if vim.fn.has("win32") == 1 then
		local argv, err = require("plugins.mason_command").windows(name, name)
		local package = vim.uv.fs_realpath(vim.fs.joinpath(root, "packages", name))
		local executable = argv and vim.uv.fs_realpath(argv[1])
		if
			not package
			or not executable
			or not vim.startswith(vim.fs.normalize(executable):lower(), vim.fs.normalize(package):lower() .. "/")
		then
			return err or name .. ": no native executable in the installed Mason package"
		end
		return nil
	end
	local expected = vim.fs.joinpath(root, "bin", name)
	local selected = vim.fn.exepath(name)
	local package = vim.uv.fs_realpath(vim.fs.joinpath(root, "packages", name))
	local executable = vim.uv.fs_realpath(expected)
	if
		vim.fn.executable(expected) ~= 1
		or selected == ""
		or not package
		or not executable
		or not vim.startswith(vim.fs.normalize(executable), vim.fs.normalize(package) .. "/")
		or vim.uv.fs_realpath(selected) ~= executable
	then
		return name .. ": the Mason executable is unavailable or not selected on PATH: " .. expected
	end
end

local function unavailable()
	if active then
		return "A previous package refresh still owns its active operation."
	end
	return require("plugins.treesitter").lock_error()
end

local function refresh(upgrade, complete)
	local blocked = unavailable()
	if blocked then
		if complete then
			complete(false, blocked)
			return
		end
		vim.notify(blocked, vim.log.levels.WARN)
		return
	end

	local registry = require("mason-registry")
	local location = require("mason-core.installer.InstallLocation").global()
	local root = require("mason.settings").current.install_root_dir
	vim.fn.mkdir(root, "p")
	local lock = vim.fs.joinpath(root, ".nvim-formatter-refresh")
	local acquired, lock_error = vim.uv.fs_mkdir(lock, 448)
	if not acquired then
		local message = "Could not acquire the Mason refresh lock " .. lock .. ": " .. tostring(lock_error)
		if complete then
			complete(false, message)
		else
			vim.notify(message, vim.log.levels.WARN)
		end
		return
	end
	local owned = vim.uv.fs_lstat(lock)
	local run = { deadline = clock_ms() + budget_ms, phase = "Mason registry" }
	local failures = {}
	active = run

	local function expire()
		if active == run and not run.expired then
			run.expired = true
			vim.notify(
				"Package refresh incomplete: "
					.. run.phase
					.. " exceeded the operation deadline. "
					.. "Outcome unknown. Its writer is still owned and no further phase will start.",
				vim.log.levels.WARN
			)
		end
	end
	vim.defer_fn(expire, budget_ms)

	local function report(updated)
		if active ~= run then
			return
		end
		if clock_ms() >= run.deadline then
			expire()
		end
		local current = vim.uv.fs_lstat(lock)
		if
			owned
			and current
			and current.type == "directory"
			and owned.dev == current.dev
			and owned.ino == current.ino
		then
			local released, err = vim.uv.fs_rmdir(lock)
			if not released then
				table.insert(failures, "Formatter refresh lock retained at " .. lock .. ": " .. tostring(err))
			end
		else
			table.insert(failures, "Formatter refresh lock ownership changed: " .. lock)
		end
		active = nil
		if complete then
			if run.expired then
				table.insert(failures, 1, run.phase .. " exceeded the operation deadline.")
			end
			complete(#failures == 0, table.concat(failures, "\n"))
		elseif run.expired then
			local detail = #failures > 0 and ("\n" .. table.concat(failures, "\n")) or ""
			vim.notify(
				"The timed-out refresh callback returned. Inspect any retained locks before retrying." .. detail,
				vim.log.levels.WARN
			)
		elseif #failures > 0 then
			vim.notify("Package refresh incomplete:\n" .. table.concat(failures, "\n"), vim.log.levels.WARN)
		elseif upgrade then
			vim.notify(
				"Mason formatters and managed Tree-sitter parsers are ready."
					.. (updated and " Restart Neovim to use the refreshed parsers." or "")
			)
		end
	end

	local function can_continue()
		if active ~= run then
			return false
		end
		if clock_ms() >= run.deadline then
			expire()
		end
		if run.expired then
			report(false)
			return false
		end
		return true
	end

	local function verify(name)
		local ok, err = pcall(function()
			if vim.tbl_contains(managed_tools, name) then
				return formatter_error(name, registry, root)
			elseif not registry.is_installed(name) then
				return name .. ": Mason did not retain the installation."
			end
		end)
		if not ok or err then
			table.insert(failures, tostring(err))
		end
	end

	local function refresh_parsers()
		if not can_continue() then
			return
		end
		run.phase = "Tree-sitter parser refresh"
		local ok, err = pcall(function()
			require("plugins.treesitter").refresh(math.max(1, run.deadline - clock_ms()), function(success, result)
				if not success then
					table.insert(failures, result)
				end
				report(success and result)
			end, upgrade)
		end)
		if not ok then
			table.insert(failures, "Tree-sitter: " .. tostring(err))
			report(false)
		end
	end

	local wanted = {}
	local function add(name)
		if upgrade or not registry.is_installed(name) then
			table.insert(wanted, name)
		else
			verify(name)
		end
	end
	for _, name in ipairs(managed_tools) do
		add(name)
	end
	if #wanted == 0 and not complete then
		refresh_parsers()
		return
	end
	if not upgrade and not complete then
		local stamp = vim.uv.fs_stat(mason_stamp)
		if stamp and os.time() - stamp.mtime.sec < 24 * 60 * 60 then
			table.insert(failures, "Missing Mason formatters (startup retry deferred): " .. table.concat(wanted, ", "))
			refresh_parsers()
			return
		end
		local stamp_written = pcall(function()
			vim.fn.mkdir(vim.fs.dirname(mason_stamp), "p")
			assert(vim.fn.writefile({ tostring(os.time()) }, mason_stamp) == 0)
		end)
		if not stamp_written then
			table.insert(failures, "Could not record the Mason formatter startup attempt.")
		end
	end

	local function install(index)
		if not can_continue() then
			return
		end
		local name = wanted[index]
		if not name then
			refresh_parsers()
			return
		end
		run.phase = "Mason package " .. name

		local attempting
		local ok, started = pcall(function()
			local package = registry.get_package(name)
			local native_lock = location:lockfile(name)
			local native_entry, native_error, native_code = vim.uv.fs_lstat(native_lock)
			if package:is_installing() or package:is_uninstalling() or native_entry or native_code ~= "ENOENT" then
				table.insert(
					failures,
					name
						.. ": preserve the active or uncertain Mason operation at "
						.. native_lock
						.. (
							native_error and not native_entry and native_code ~= "ENOENT" and (": " .. native_error)
							or ""
						)
				)
				return false
			end
			local latest = package:get_latest_version()
			if package:is_installed() and (not upgrade or package:get_installed_version() == latest) then
				verify(name)
				return false
			end
			attempting = package
			package:install(
				{ version = latest },
				vim.schedule_wrap(function(success, result)
					if not success then
						table.insert(failures, name .. ": " .. tostring(result))
					else
						verify(name)
					end
					install(index + 1)
				end)
			)
			return true
		end)
		if not ok then
			table.insert(failures, name .. ": " .. tostring(started))
			if attempting and attempting:is_installing() then
				run.expired = true
				vim.notify(
					"Package refresh incomplete: "
						.. name
						.. " may still own an installation. "
						.. "Its lease is retained until Mason reports settlement.",
					vim.log.levels.WARN
				)
				return
			end
		end
		if not ok or not started then
			install(index + 1)
		end
	end

	local registry_pending = true
	local ok, err = pcall(
		registry.refresh,
		vim.schedule_wrap(function(success, result)
			if not registry_pending then
				return
			end
			registry_pending = false
			if success then
				if complete then
					local mapping = require("mason-lspconfig").get_mappings().lspconfig_to_package
					for _, server in ipairs(require("functions.package_requirements").mason_servers) do
						if mapping[server] then
							add(mapping[server])
						else
							table.insert(failures, "No Mason package for language server " .. server)
						end
					end
				end
				install(1)
			else
				table.insert(failures, "Mason registry: " .. tostring(result))
				refresh_parsers()
			end
		end)
	)
	if not ok then
		registry_pending = false
		table.insert(failures, "Mason registry: " .. tostring(err))
		refresh_parsers()
	end
end

function packages.provision()
	assert(vim.env.NEOVIM_NO_PROVISION ~= "1", "Provisioning is disabled for this profile")
	local ready, detail
	refresh(false, function(success, message)
		ready, detail = success, message
	end)
	assert(
		vim.wait(budget_ms + 1000, function()
			return ready ~= nil
		end, 50),
		"Mason or Tree-sitter did not settle. Inspect any retained locks before retrying."
	)
	assert(ready, detail)
end

function packages.update()
	if vim.env.NEOVIM_NO_PROVISION == "1" then
		vim.notify("Package refresh is disabled in this provisioned profile.", vim.log.levels.WARN)
		return
	end
	local blocked = unavailable()
	if blocked then
		vim.notify(blocked, vim.log.levels.WARN)
		return
	end
	if
		vim.fn.confirm("Save modified buffers and refresh Mason formatters and Tree-sitter parsers?", "&Yes\n&No", 2)
		~= 1
	then
		return
	end
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if
			vim.api.nvim_buf_is_loaded(buf)
			and vim.bo[buf].modified
			and not config.buffer.safe_update("Package refresh", false, buf)
		then
			vim.notify("Package refresh cancelled because a modified buffer could not be saved.", vim.log.levels.WARN)
			return
		end
	end
	refresh(true)
end

function packages.setup()
	if vim.env.NEOVIM_NO_PROVISION == "1" or vim.env.NEOVIM_EXPLICIT_PROVISION == "1" then
		return
	end
	local function after_startup()
		vim.defer_fn(function()
			if not active then
				refresh(false)
			end
		end, 3000)
	end
	if vim.v.vim_did_enter == 1 then
		after_startup()
	else
		vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = after_startup })
	end
end

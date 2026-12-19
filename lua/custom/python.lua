-- Editor-owned Python tools. Project environments are resolved, never modified.
local M = {}
local fs = vim.uv or vim.loop
local root = vim.fs.joinpath(vim.fn.stdpath("data"), "uv-tools")
local uv_version = "0.13.9"
local python_version = "3.12"
local tools = {
	provider = { package = "pynvim", version = "0.6.0", module = "pynvim" },
	autopep8 = { package = "autopep8", version = "2.3.2", module = "autopep8" },
	["clang-format"] = { package = "clang-format", version = "21.1.8", module = "clang_format" },
	["cmake-format"] = { package = "cmakelang", version = "0.6.13", module = "cmakelang", extra = "yaml" },
	["cmake-language-server"] = {
		package = "cmake-language-server",
		version = "0.1.11",
		module = "cmake_language_server.server",
		dependencies = {
			{ package = "pygls", version = "1.3.1" },
			{ package = "cmake", version = "4.5.1", command = "cmake" },
		},
	},
}
local configured = false

local function safe_directory(path)
	local entry = fs.fs_lstat(path)
	return not entry or entry.type == "directory"
end

local function safe_layout(name)
	for _, path in ipairs({
		root,
		vim.fs.joinpath(root, "tools"),
		vim.fs.joinpath(root, "bin"),
		vim.fs.joinpath(root, "python"),
		vim.fs.joinpath(root, "cache"),
		vim.fs.joinpath(root, "uv-bin"),
	}) do
		if not safe_directory(path) then
			return false, "Refusing a linked or non-directory editor tool path: " .. path
		end
	end
	local spec = tools[name]
	if spec then
		local environment = vim.fs.joinpath(root, "tools", spec.package)
		if
			not safe_directory(environment)
			or not safe_directory(vim.fs.joinpath(environment, M.is_windows() and "Scripts" or "bin"))
		then
			return false, "Refusing a linked or non-directory tool environment: " .. environment
		end
	end
	return true
end

function M.is_windows()
	return vim.fn.has("win32") == 1
end

function M.platform()
	return M.is_windows() and "win32" or (vim.fn.has("macunix") == 1 and "darwin" or "linux")
end

local function normalized(path)
	path = path:gsub("\\", "/"):gsub("/+$", "")
	return M.is_windows() and path:lower() or path
end

local function within(path, directory)
	local value = normalized(path)
	local parent = normalized(directory)
	return value == parent or value:sub(1, #parent + 1) == parent .. "/"
end

local function native_binary(path)
	if type(path) ~= "string" or path == "" or vim.fn.executable(path) ~= 1 then
		return false
	end
	if not path:match("^/") and not path:match("^%a:[/\\]") and not path:match("^\\\\") then
		return false
	end
	local descriptor = fs.fs_open(path, "r", 0)
	if not descriptor then
		return false
	end
	local header = fs.fs_read(descriptor, 4, 0)
	fs.fs_close(descriptor)
	if M.is_windows() then
		return type(header) == "string" and header:sub(1, 2) == "MZ"
	end
	if vim.fn.has("macunix") == 1 then
		return header == "\207\250\237\254"
			or header == "\254\237\250\207"
			or header == "\202\254\186\190"
			or header == "\190\186\254\202"
	end
	return header == "\127ELF"
end

local function child_env(overrides)
	local env = {}
	local inherited = vim.fn.environ()
	for name, value in pairs(overrides or {}) do
		inherited[name] = value
	end
	for name, value in pairs(inherited) do
		local upper = name:upper()
		if
			not upper:match("^UV_")
			and not upper:match("^PYTHON")
			and not upper:match("^NVIM_UV_")
			and upper ~= "VIRTUAL_ENV"
			and upper ~= "VIRTUAL_ENV_PROMPT"
		then
			env[name] = value
		elseif
			upper == "UV_OFFLINE"
			or upper == "UV_PYTHON_DOWNLOADS"
			or upper == "UV_NO_BUILD"
			or upper == "UV_SYSTEM_CERTS"
			or upper == "UV_NATIVE_TLS"
		then
			-- Respect restrictive network/build policy; do not inherit settings
			-- that redirect installation, Python selection, or package sources.
			env[upper] = value
		end
	end
	env.UV_TOOL_DIR = vim.fs.joinpath(root, "tools")
	env.UV_TOOL_BIN_DIR = vim.fs.joinpath(root, "bin")
	env.UV_PYTHON_INSTALL_DIR = vim.fs.joinpath(root, "python")
	env.UV_CACHE_DIR = vim.fs.joinpath(root, "cache")
	env.UV_NO_CONFIG = "1"
	env.UV_NO_MODIFY_PATH = "1"
	if not env.UV_SYSTEM_CERTS and not env.UV_NATIVE_TLS then
		env.UV_SYSTEM_CERTS = "true"
	end
	return env, inherited
end

-- Conform/RPC merge their environment with the editor's environment. Empty
-- values explicitly neutralize removed inherited settings without global edits.
function M.tool_env(overrides)
	local env, inherited = child_env(overrides)
	env.PYTHONHOME = ""
	env.PYTHONPATH = ""
	env.PYTHONNOUSERSITE = "1"
	env.PYTHONSAFEPATH = "1"
	for name in pairs(inherited) do
		local upper = name:upper()
		if
			not env[name]
			and (
				upper:match("^PYTHON")
				or upper:match("^UV_")
				or upper:match("^NVIM_UV_")
				or upper == "VIRTUAL_ENV"
				or upper == "VIRTUAL_ENV_PROMPT"
			)
		then
			env[name] = M.is_windows() and env[upper] or ""
		end
	end
	return env
end

local function run(argv, options)
	options = options or {}
	local stdout, stderr = {}, {}
	local ok, job = pcall(vim.fn.jobstart, argv, {
		cwd = options.cwd,
		env = options.env or child_env(),
		clear_env = true,
		stdout_buffered = true,
		stderr_buffered = true,
		on_stdout = function(_, data)
			stdout = data or {}
		end,
		on_stderr = function(_, data)
			stderr = data or {}
		end,
	})
	if not ok or job <= 0 then
		return nil, "Could not execute " .. argv[1] .. ": " .. tostring(job)
	end
	-- jobstart has consistently supported dictionary environments with
	-- clear_env, including older development builds with a vim.system bug.
	local code = vim.fn.jobwait({ job }, options.timeout or 10000)[1]
	if code < 0 then
		vim.fn.jobstop(job)
		return nil, argv[1] .. " timed out or was interrupted", true
	end
	if code ~= 0 then
		local detail = table.concat(stderr, "\n"):gsub("\r\n", "\n"):gsub("%s+$", "")
		return nil, argv[1] .. " exited " .. tostring(code) .. ": " .. detail:sub(1, 2000)
	end
	return table.concat(stdout, "\n"):gsub("\r\n", "\n"):gsub("%s+$", "")
end

local function native_python(path, expected_prefix)
	if not native_binary(path) then
		return false, "Not an executable native Python interpreter: " .. tostring(path)
	end
	-- A project .venv can retain an obsolete base even after activation hooks
	-- are removed. This is a rejection guard, never a discovery/fallback path.
	local script = "import os, sys; assert not os.path.isdir(os.path.join(sys.base_prefix, 'conda-meta')), "
		.. "'Project Python uses a retired distribution; recreate its environment with uv'; "
		.. "assert len(sys.argv) == 1 or os.path.normcase(os.path.realpath(sys.prefix)) == "
		.. "os.path.normcase(os.path.realpath(sys.argv[1])), 'Expected the selected project virtual environment'; "
		.. "print(str(sys.version_info[0]) + ':' + sys.platform)"
	local argv = { path, "-I", "-c", script }
	if expected_prefix then
		table.insert(argv, expected_prefix)
	end
	local output, err = run(argv, { timeout = 30000 })
	if output ~= ("3:" .. M.platform()) then
		return false, err or "Python must match the operating system running Neovim."
	end
	return true
end

local function native_trust_path(path)
	return not path:find("[\r\n]") and fs.fs_realpath(vim.fs.normalize(path)) == path
end

local function trusted_project(project_root)
	if not project_root:find("|", 1, true) then
		return vim.secure.read(project_root) == true
	end
	-- Neovim 0.11's View action interpolates the path in an Ex command.
	-- With a literal separator, only consult a native trust entry that the
	-- user has already approved by using the explicit trust command.
	local path = vim.fs.joinpath(vim.fn.stdpath("state"), "trust")
	local ok, lines = pcall(vim.fn.readfile, path)
	local decision
	if ok then
		for _, line in ipairs(lines) do
			local kind, name = line:match("^(%S+) (.+)$")
			if name == project_root then
				decision = kind
			end
		end
	end
	return decision == "directory"
end

function M.trust_project(project_root)
	local path = fs.fs_realpath(project_root)
	if not path or vim.fn.isdirectory(path) ~= 1 or not native_trust_path(path) then
		return false, "The project directory cannot be recorded by Neovim's trust database."
	end
	if vim.fn.confirm("Allow Python execution from this project directory?\n" .. path, "&No\n&Yes", 1) ~= 2 then
		return false
	end
	local existing = vim.api.nvim_list_bufs()
	local buffer = vim.fn.bufadd(path)
	if buffer <= 0 then
		return false, "Could not represent the project directory for Neovim's trust command."
	end
	local ok, allowed, reason = pcall(vim.secure.trust, { action = "allow", bufnr = buffer })
	if not vim.tbl_contains(existing, buffer) then
		pcall(vim.api.nvim_buf_delete, buffer, {})
	end
	if not ok then
		return false, allowed
	end
	return allowed, reason
end

function M.project_python(project_root, requested)
	if type(project_root) ~= "string" or project_root == "" then
		return nil, "No project root is available."
	end
	project_root = fs.fs_realpath(project_root)
	if not project_root then
		return nil, "The project root is unavailable."
	end
	if not native_trust_path(project_root) then
		return nil, "The project directory cannot be recorded by Neovim's trust database."
	end
	local python, expected_prefix = requested, nil
	if type(python) ~= "string" or python == "" then
		expected_prefix = vim.fs.joinpath(project_root, ".venv")
		python = M.is_windows() and vim.fs.joinpath(expected_prefix, "Scripts", "python.exe")
			or vim.fs.joinpath(expected_prefix, "bin", "python")
	end
	-- Skip the trust prompt if no interpreter is present. Validation and the
	-- Pyright handoff then share the native project's directory trust decision.
	if vim.fn.executable(python) ~= 1 then
		return nil,
			"Project Python is unavailable; prepare the project's native .venv with uv or select a native interpreter."
	end
	if not trusted_project(project_root) then
		return nil, "Use :PyrightTrustProject to enable Pyright's Python execution for this directory."
	end
	local ok, err = native_python(python, expected_prefix)
	if not ok then
		return nil, "Project Python is unavailable; prepare the project's native .venv with uv. " .. err
	end
	return python
end

local function tool_paths(name)
	local spec = tools[name]
	if not spec then
		return nil
	end
	local environment = vim.fs.joinpath(root, "tools", spec.package)
	local python = M.is_windows() and vim.fs.joinpath(environment, "Scripts", "python.exe")
		or vim.fs.joinpath(environment, "bin", "python")
	local executable = name == "provider" and python
		or (
			M.is_windows() and vim.fs.joinpath(environment, "Scripts", name .. ".exe")
			or vim.fs.joinpath(root, "bin", name)
		)
	return spec, python, executable, environment
end

function M.tool_sibling(executable, name)
	local launcher = fs.fs_realpath(executable)
	local path = launcher and vim.fs.joinpath(vim.fs.dirname(launcher), name .. (M.is_windows() and ".exe" or ""))
	local resolved = path and fs.fs_realpath(path)
	if
		resolved
		and within(resolved, vim.fs.dirname(launcher))
		and vim.fn.executable(path) == 1
		and (not M.is_windows() or native_binary(path))
	then
		return path
	end
end

function M.installed(name)
	local spec, python, executable, environment = tool_paths(name)
	if not spec or not safe_layout(name) or vim.fn.executable(executable) ~= 1 or not native_binary(python) then
		return nil
	end
	local launcher = fs.fs_realpath(executable)
	if
		name ~= "provider"
		and (
			not launcher
			or not within(launcher, fs.fs_realpath(environment) or environment)
			or (M.is_windows() and not native_binary(executable))
		)
	then
		return nil
	end
	-- Environment-directory timestamps do not describe the contents of
	-- site-packages. Check installed metadata and imports on every use.
	local script = table.concat({
		"import importlib, importlib.metadata, sys",
		"from pathlib import Path",
		"assert '.'.join(map(str, sys.version_info[:2])) == sys.argv[1]",
		"prefix = Path(sys.prefix).resolve()",
		"def check_distribution(package, version):",
		"    distribution = importlib.metadata.distribution(package)",
		"    assert distribution.version == version",
		"    assert Path(distribution.locate_file('')).resolve().is_relative_to(prefix)",
		"def check_import(name):",
		"    module = importlib.import_module(name)",
		"    paths = [module.__file__] if module.__file__ else list(module.__path__)",
		"    assert paths and all(Path(path).resolve().is_relative_to(prefix) for path in paths)",
		"check_distribution(sys.argv[2], sys.argv[3])",
		"check_import(sys.argv[4])",
		"if sys.argv[5]: check_import(sys.argv[5])",
		"for i in range(6, len(sys.argv), 2):",
		"    check_distribution(sys.argv[i], sys.argv[i + 1])",
		"    check_import(sys.argv[i])",
		"print(sys.platform)",
		"print(sys.prefix)",
		"print(sys.base_prefix)",
	}, "\n")
	local argv = {
		python,
		"-I",
		"-B",
		"-c",
		script,
		python_version,
		spec.package,
		spec.version,
		spec.module,
		spec.extra or "",
	}
	for _, dependency in ipairs(spec.dependencies or {}) do
		if dependency.command and not M.tool_sibling(executable, dependency.command) then
			return nil
		end
		vim.list_extend(argv, { dependency.package, dependency.version })
	end
	local output = run(argv)
	if not output then
		return nil
	end
	local platform, prefix, base = output:match("^([^\n]+)\n([^\n]+)\n([^\n]+)$")
	local actual_root = fs.fs_realpath(environment) or environment
	local managed_root = fs.fs_realpath(vim.fs.joinpath(root, "python")) or vim.fs.joinpath(root, "python")
	prefix = prefix and fs.fs_realpath(prefix)
	base = base and fs.fs_realpath(base)
	if
		platform ~= M.platform()
		or not prefix
		or normalized(prefix) ~= normalized(actual_root)
		or not base
		or not within(base, managed_root)
	then
		return nil
	end
	return executable
end

local function usable_uv(path)
	if not native_binary(path) then
		return false
	end
	local output = run({ path, "--version" })
	if not output then
		return false
	end
	local major, minor = output:match("^uv (%d+)%.(%d+)%.%d+")
	return major ~= nil and (tonumber(major) > 0 or tonumber(minor) >= 8)
end

local function discover_uv()
	local name = M.is_windows() and "uv.exe" or "uv"
	local home = M.is_windows() and vim.env.USERPROFILE or vim.env.HOME
	local candidates = { vim.fn.exepath(name), vim.fs.joinpath(root, "uv-bin", name) }
	if home and home ~= "" then
		table.insert(candidates, vim.fs.joinpath(home, ".local", "bin", name))
	end
	for _, path in ipairs(candidates) do
		if usable_uv(path) then
			return path
		end
	end
end

local function install_uv(lock)
	local destination = vim.fs.joinpath(root, "uv-bin")
	local existing = fs.fs_lstat(destination)
	if existing then
		return nil,
			"Private uv installation is incomplete or incompatible; inspect without overwriting: " .. destination
	end
	local env = child_env()
	if env.UV_OFFLINE and env.UV_OFFLINE ~= "0" and env.UV_OFFLINE:lower() ~= "false" then
		return nil, "uv is missing and UV_OFFLINE forbids downloading its installer."
	end
	if M.is_windows() then
		local uncertain
		local ok, err = pcall(require("plugins.windows_tools").install_uv, root, function(cwd, argv)
			local output, failure, unknown = run(argv, { cwd = cwd, env = env, timeout = 120000 })
			uncertain = unknown
			assert(output, failure)
			return output
		end)
		if not ok then
			return nil, err, uncertain
		end
		local executable = vim.fs.joinpath(destination, "uv.exe")
		if not usable_uv(executable) then
			return nil, "The uv archive did not produce a usable native executable: " .. executable
		end
		return executable
	end

	env.UV_UNMANAGED_INSTALL = destination
	local installer = vim.fs.joinpath(lock, "install.sh")
	local curl, shell = vim.fn.exepath("curl"), vim.fn.exepath("sh")
	if not native_binary(curl) or not native_binary(shell) then
		return nil, "Native curl and sh are required to bootstrap uv."
	end
	local output, err, uncertain = run({
		curl,
		"--fail",
		"--show-error",
		"--location",
		"--proto",
		"=https",
		"--proto-redir",
		"=https",
		"--tlsv1.2",
		"--connect-timeout",
		"15",
		"--max-time",
		"55",
		"--output",
		installer,
		"https://astral.sh/uv/" .. uv_version .. "/install.sh",
	}, { env = env, timeout = 60000 })
	if output then
		output, err, uncertain = run({ shell, installer }, { env = env, timeout = 60000 })
	end
	if not uncertain then
		fs.fs_unlink(installer)
	end
	if not output then
		return nil, err, uncertain
	end
	local executable = vim.fs.joinpath(destination, "uv")
	if not usable_uv(executable) then
		return nil, "The uv installer did not produce a usable native executable: " .. executable
	end
	return executable
end

function M.ensure(name)
	local spec = tools[name]
	if not spec then
		return nil, "Unknown editor tool: " .. tostring(name)
	end
	local safe, layout_error = safe_layout(name)
	if not safe then
		return nil, layout_error
	end
	local _, python, _, environment = tool_paths(name)
	if fs.fs_lstat(environment) and not native_binary(python) then
		return nil,
			"Existing tool environment is incomplete or belongs to another operating system; inspect without overwriting: "
				.. environment
	end
	local present = M.installed(name)
	if present then
		return present
	end
	if vim.env.NEOVIM_NO_PROVISION == "1" then
		return nil, "Private tool prerequisite is missing or invalid: " .. name
	end
	local made, mkdir_error = pcall(vim.fn.mkdir, root, "p", 448)
	if not made then
		return nil, "Cannot create editor tool directory: " .. tostring(mkdir_error)
	end
	local lock = vim.fs.joinpath(root, "install.lock")
	if not fs.fs_mkdir(lock, 448) then
		return nil, "Editor tool installation is already running or left a lock. Inspect before retrying: " .. lock
	end
	local owned = fs.fs_lstat(lock)
	local ok, executable, err, uncertain = pcall(function()
		local installed = M.installed(name)
		if installed then
			return installed
		end
		local uv = discover_uv()
		local reason, unknown
		if not uv then
			uv, reason, unknown = install_uv(lock)
		end
		if not uv then
			return nil, reason, unknown
		end
		local package = spec.package .. (spec.extra and "[" .. spec.extra .. "]" or "") .. "==" .. spec.version
		local argv = {
			uv,
			"tool",
			"install",
			"--no-config",
			"--managed-python",
			"--python",
			python_version,
			"--no-progress",
		}
		if fs.fs_lstat(environment) then
			table.insert(argv, "--reinstall")
		end
		for _, dependency in ipairs(spec.dependencies or {}) do
			vim.list_extend(argv, { "--with", dependency.package .. "==" .. dependency.version })
		end
		table.insert(argv, package)
		local output, install_error, unknown_install = run(argv, { cwd = root, timeout = 60000 })
		if not output then
			return nil, install_error, unknown_install
		end
		installed = M.installed(name)
		if not installed then
			return nil, "uv completed but the pinned tool failed validation: " .. name
		end
		return installed
	end)
	local current = fs.fs_lstat(lock)
	if
		not uncertain
		and owned
		and current
		and current.type == "directory"
		and current.ino == owned.ino
		and current.dev == owned.dev
	then
		if not M.is_windows() then
			fs.fs_unlink(vim.fs.joinpath(lock, "install.sh"))
		end
		fs.fs_rmdir(lock)
	end
	if not ok then
		return nil, "Editor tool setup failed: " .. tostring(executable)
	end
	if uncertain then
		return nil,
			(err or "Installation outcome is unknown.")
				.. " The lock was retained because descendant processes may still be active. Inspect before recovery: "
				.. lock
	end
	return executable, err
end

function M.tool_keys()
	local names = {}
	for name in pairs(tools) do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

function M.setup()
	if configured then
		return
	end
	configured = true
	vim.g.python_host_prog = nil
	local provider = M.installed("provider")
	local unsafe_environment
	local affects_provider = {
		PYTHONHOME = true,
		PYTHONPATH = true,
		PYTHONUSERBASE = true,
		PYTHONSTARTUP = true,
		PYTHONINSPECT = true,
		PYTHONWARNINGS = true,
		PYTHONPLATLIBDIR = true,
	}
	for name, value in pairs(vim.fn.environ()) do
		if affects_provider[name:upper()] and value ~= "" then
			unsafe_environment = name
			break
		end
	end
	if provider and unsafe_environment then
		provider = nil
		vim.notify(
			"Python provider disabled: "
				.. unsafe_environment
				.. " affects Neovim's native provider process. Restart from a clean environment; no global settings were changed.",
			vim.log.levels.WARN
		)
	end
	if provider then
		vim.g.python3_host_prog = provider
		vim.g.loaded_python3_provider = nil
	else
		vim.g.python3_host_prog = nil
		vim.g.loaded_python3_provider = 0
	end
	vim.api.nvim_create_user_command("UvToolsInstall", function(args)
		local name = args.args ~= "" and args.args or "provider"
		local executable, err = M.ensure(name)
		if not executable then
			error(err)
		end
		vim.notify(
			"Ready: "
				.. name
				.. " ("
				.. executable
				.. ")"
				.. (name == "provider" and ". Restart Neovim to activate its Python provider." or ""),
			vim.log.levels.INFO
		)
	end, {
		nargs = "?",
		complete = function()
			return M.tool_keys()
		end,
		desc = "Install only the requested editor-owned Python tool using native uv",
	})
end

return M

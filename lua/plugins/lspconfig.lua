-----------------------------------------------------------
-- LSP-CONFIG (runs after mason-lspconfig is loaded)     --
-----------------------------------------------------------
vim.lsp.log.set_level("error")

-- basic deps ---------------------------------------------------------------
local ok_cmp, cmp_lsp = pcall(require, "cmp_nvim_lsp")
local mlsp = require("mason-lspconfig") -- already on rtp
if not ok_cmp then
	vim.notify("lspconfig: missing dependency", vim.log.levels.ERROR)
	return
end

local python_tools = require("custom.python")
local mason_command = require("plugins.mason_command")

-- capabilities -------------------------------------------------------------
local capabilities = cmp_lsp.default_capabilities()

-- Disable LSP "watched files" dynamic registration to prevent Neovim's native fs watcher
-- from trying to watch protected/system paths on Windows (e.g. C:\Windows\Temp) and erroring with EPERM.
capabilities.workspace = capabilities.workspace or {}
capabilities.workspace.didChangeWatchedFiles = capabilities.workspace.didChangeWatchedFiles or {}
capabilities.workspace.didChangeWatchedFiles.dynamicRegistration = false

-- on-attach ---------------------------------------------------------------
local function on_attach(event)
	local map = function(lhs, rhs)
		vim.keymap.set("n", lhs, rhs, { buffer = event.buf, silent = true })
	end

	map("gd", vim.lsp.buf.definition)
	map("gD", vim.lsp.buf.declaration)
	map("K", vim.lsp.buf.hover)
	map("gi", vim.lsp.buf.implementation)
	map("<space>rn", vim.lsp.buf.rename)
	map("<space>ca", vim.lsp.buf.code_action)
	map("<space>f", function()
		vim.lsp.buf.format({ async = true })
	end)
end

vim.api.nvim_create_autocmd("LspAttach", {
	group = vim.api.nvim_create_augroup("UserLspMappings", { clear = true }),
	callback = on_attach,
})

-- root_dir helpers (Neovim 0.11+ signature: (bufnr, on_dir)) ---------------
local function git_root_dir(bufnr, on_dir)
	-- Resolve the requested buffer, not whichever buffer happens to be current.
	on_dir(vim.api.nvim_buf_get_name(bufnr) == "" and vim.fn.getcwd() or config.git.root(bufnr))
end

local function pyright_root_dir(bufnr, on_dir)
	local function use_root(path)
		on_dir(vim.uv.fs_realpath(path) or path)
	end
	local fname = vim.api.nvim_buf_get_name(bufnr)
	if type(fname) == "string" and fname ~= "" then
		local root = vim.fs.root(fname, {
			"pyrightconfig.json",
			"pyproject.toml",
			"uv.lock",
			"setup.py",
			"setup.cfg",
			"requirements.txt",
			"Pipfile",
			".git",
		})

		if root then
			use_root(root)
			return
		end
	end

	git_root_dir(bufnr, use_root)
end

local function start_server(command, dispatchers, cfg, env)
	return vim.lsp.rpc.start(command, dispatchers, {
		cwd = cfg.cmd_cwd or cfg.root_dir,
		env = env or cfg.cmd_env,
		detached = cfg.detached,
	})
end

local function command_for(package_name, command, npm_name, env)
	if python_tools.is_windows() then
		local argv, err = mason_command.windows(package_name, command, npm_name, env)
		if not argv then
			error(err, 0)
		end
		return argv
	end
	return { command }
end

-- Preserve defaults for other servers the user has installed through Mason.
vim.lsp.config("*", {
	capabilities = capabilities,
	flags = { debounce_text_changes = 150 },
})

-- clangd ------------------------------------------------------------------
vim.lsp.config("clangd", {
	root_dir = git_root_dir,
	cmd = function(dispatchers, cfg)
		local command = command_for("clangd", "clangd")
		table.insert(command, "--background-index")
		local build = vim.fs.joinpath(cfg.root_dir or vim.fn.getcwd(), "build", "Release")
		if vim.fn.filereadable(vim.fs.joinpath(build, "compile_commands.json")) == 1 then
			table.insert(command, "--compile-commands-dir=" .. build)
		end
		return start_server(command, dispatchers, cfg)
	end,
})

-- lua_ls -----------------------------------------------------------------
vim.lsp.config("lua_ls", {
	settings = {
		Lua = {
			runtime = { version = "LuaJIT" },
			diagnostics = { globals = { "vim", "config" } },
			workspace = { checkThirdParty = false },
			telemetry = { enable = false },
		},
	},
	root_dir = git_root_dir,
})

-- pyright ----------------------------------------------------------------
local stock_pyright_attach = vim.lsp.config.pyright.on_attach
local function pyright_attach(client, bufnr)
	if stock_pyright_attach then
		stock_pyright_attach(client, bufnr)
	end
	vim.api.nvim_buf_create_user_command(bufnr, "LspPyrightSetPythonPath", function(args)
		local paths = {}
		for _, active in ipairs(vim.lsp.get_clients({ bufnr = bufnr, name = "pyright" })) do
			local path, err = python_tools.project_python(active.root_dir, args.args)
			if not path then
				vim.notify("pyright: " .. err, vim.log.levels.ERROR)
				return
			end
			paths[active] = path
		end
		for active, path in pairs(paths) do
			active.settings.python.pythonPath = path
			active:notify("workspace/didChangeConfiguration", { settings = active.settings })
		end
	end, { desc = "Select a native interpreter for the trusted project", nargs = 1, complete = "file", force = true })
end

vim.api.nvim_create_user_command("PyrightTrustProject", function()
	local buf = vim.api.nvim_get_current_buf()
	pyright_root_dir(buf, function(root)
		local allowed, err = python_tools.trust_project(root)
		if allowed then
			vim.api.nvim_exec_autocmds("FileType", { group = "nvim.lsp.enable", buffer = buf, modeline = false })
		elseif err then
			vim.notify("pyright: " .. tostring(err), vim.log.levels.ERROR)
		end
	end)
end, { desc = "Authorize the current project directory for Pyright" })

vim.lsp.config("pyright", {
	on_attach = pyright_attach,
	cmd = function(dispatchers, cfg)
		cfg.settings = cfg.settings or {}
		cfg.settings.python = cfg.settings.python or {}
		local interpreter, err = python_tools.project_python(cfg.root_dir, cfg.settings.python.pythonPath)

		if not interpreter then
			-- Neovim 0.11 catches creation errors; a nil RPC return is not supported.
			error("pyright: " .. (err or "no native project interpreter; prepare the project environment first"), 0)
		end

		-- This is the client's resolved configuration, not a shared global setting.
		cfg.settings.python.pythonPath = interpreter
		local env = python_tools.tool_env(cfg.cmd_env)
		local command = command_for("pyright", "pyright-langserver", "pyright", env)
		if not python_tools.is_windows() then
			command[1] = vim.fs.joinpath(require("mason.settings").current.install_root_dir, "bin", command[1])
		end
		table.insert(command, "--stdio")
		return start_server(command, dispatchers, cfg, env)
	end,
	settings = {
		python = {
			analysis = {
				extraPaths = { "" },
			},
		},
	},
	root_dir = pyright_root_dir,
})

-- cmake ------------------------------------------------------------------
vim.lsp.config("cmake", {
	cmd = function(dispatchers, cfg)
		local executable, err = python_tools.ensure("cmake-language-server")
		if not executable then
			error("cmake: " .. (err or "the editor-owned language server is unavailable"), 0)
		end
		cfg.init_options = vim.tbl_extend("keep", cfg.init_options or {}, {
			cmakeExecutable = assert(
				python_tools.tool_sibling(executable, "cmake"),
				"cmake: the editor-owned CMake executable is unavailable"
			),
		})
		return start_server({ executable }, dispatchers, cfg, python_tools.tool_env(cfg.cmd_env))
	end,
	root_dir = git_root_dir,
})

-- jsonls -----------------------------------------------------------------
vim.lsp.config("jsonls", {
	root_dir = git_root_dir,
})

-- texlab -----------------------------------------------------------------
vim.lsp.config("texlab", {
	root_dir = git_root_dir,
})

if python_tools.is_windows() then
	local function use_native_server(server, package_name, command, npm_name)
		vim.lsp.config(server, {
			cmd = function(dispatchers, cfg)
				local argv = command_for(package_name, command, npm_name, cfg.cmd_env)
				if npm_name then
					table.insert(argv, "--stdio")
				end
				return vim.lsp.rpc.start(argv, dispatchers, {
					cwd = cfg.cmd_cwd,
					env = cfg.cmd_env,
					detached = cfg.detached,
				})
			end,
		})
	end
	use_native_server("lua_ls", "lua-language-server", "lua-language-server")
	use_native_server("jsonls", "json-lsp", "vscode-json-language-server", "vscode-langservers-extracted")
	use_native_server("texlab", "texlab", "texlab")
end

-- Configure every override before Mason enables installed clients (including
-- other servers the user installed). Python CMake has only the UV-backed owner.
if vim.env.NEOVIM_NO_PROVISION == "1" or vim.env.NEOVIM_EXPLICIT_PROVISION == "1" then
	-- setup() refreshes Mason's registries even with an empty install list.
	for _, name in ipairs(mlsp.get_installed_servers()) do
		if name ~= "cmake" and name ~= "stylua" then
			vim.lsp.enable(name)
		end
	end
else
	mlsp.setup({
		ensure_installed = require("functions.package_requirements").mason_servers,
		automatic_enable = { exclude = { "cmake", "stylua" } },
	})
end
vim.lsp.enable("cmake")

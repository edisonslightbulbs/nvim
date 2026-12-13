vim.g.loaded_ruby_provider = 0

-- An empty activation marker is not a virtual environment. Neovim's provider
-- healthcheck otherwise tries to run a nonexistent project `python` command.
if os.getenv("VIRTUAL_ENV") == "" then
	vim.env.VIRTUAL_ENV = nil
end

-- Table for path functions and variables
_G.config = _G.config or {}
_G.config.host = {}

-- Determine the operating system using vim.loop.os_uname()
local os_name = vim.loop.os_uname().sysname

-- helpers -----------------------------------------------------------------
local function _set_prog_or_warn(var_name, path, warn_msg)
	if path ~= "" and vim.fn.executable(path) == 1 then
		vim.g[var_name] = path
	else
		if warn_msg and warn_msg ~= "" then
			vim.notify(warn_msg, vim.log.levels.WARN)
		end
	end
end

-- Keep the editor provider independent of project interpreters.
-- Provision once with :UvToolsInstall provider; ordinary startup is offline.
require("custom.python").setup()

-- ruby provider (optional) ------------------------------------------------
-- local ruby = vim.fn.exepath("ruby")
-- if ruby ~= "" then
--   vim.g.ruby_host_prog = ruby
-- else
--   if os_name == "Windows_NT" then
--     -- keep your previous fallback path, but only if it exists
--     local ruby_fallback = "C:\\tools\\ruby33\\bin\\ruby.exe"
--     _set_prog_or_warn(
--       "ruby_host_prog",
--       ruby_fallback,
--       "ruby not found in PATH and fallback not found: " .. ruby_fallback
--     )
--   else
--     vim.notify("ruby not found in PATH!", vim.log.levels.WARN)
--   end
-- end

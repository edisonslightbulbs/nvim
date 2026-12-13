-- table for clang functions and variables
_G.config.clang = {}

config.clang.path = config.path.join(vim.fn.stdpath("config"), "format", ".clang-format")

if config.path.exists(config.clang.path) == false then
	error("Unable to resolve " .. config.clang.path)
end

-- Conform uses the bundled style directly without writing project files.

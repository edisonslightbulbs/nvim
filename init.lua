-- config table for global variables
if vim.fn.has("nvim-0.11.3") == 0 or vim.fn.has("nvim-0.12") == 1 then
	error(
		"This configuration requires Neovim 0.11.3–0.11.x (tested: 0.11.7); nvim-treesitter master does not support 0.12"
	)
end

-- Keep the Lua bytecode cache outside Temp, which may be cleared while Neovim is running.
vim.loader.path = vim.fn.stdpath("data") .. "/luac"
vim.fn.mkdir(vim.loader.path, "p")

_G.config = {}

require("functions")
require("format")
require("custom")
require("keybinds")
require("plugins")

-- to inspect _G.config: print global functions and variables
-- :lua for k, v in pairs(_G) do print(k .. ':', v) end

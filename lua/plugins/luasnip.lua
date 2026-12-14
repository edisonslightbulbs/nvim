-- print("-- setting up luasnip")

local status, luasnip = pcall(require, "luasnip")
if not status then
	print("-- something went wrong while setting up luasnip!")
	return
end

local loader = require("luasnip.loaders.from_vscode")

-- load cpp snippets from rafamadriz/friendly-snippets
loader.lazy_load()

-- Prefer custom snippets when they share triggers with friendly-snippets.
loader.lazy_load({ paths = { config.path.snippets }, default_priority = 2000 })

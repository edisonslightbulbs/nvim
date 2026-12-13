-- Shared by the editor and the explicit dotfiles provisioner.
return {
	version = 1,
	mason_formatters = { "stylua", "yamlfmt", "latexindent" },
	mason_servers = { "clangd", "pyright", "lua_ls", "jsonls", "texlab" },
	refresh_parsers = function(budget_ms, callback)
		require("plugins.treesitter").refresh(budget_ms, callback)
	end,
}

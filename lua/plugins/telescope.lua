require("telescope").setup({})

local function options()
	return {
		cwd = config.git.root(),
		file_ignore_patterns = {
			"%.metainfo$",
			"%.git[/\\]",
			"^spell[/\\]",
			"^build[/\\]",
			"^cache[/\\]",
			"^deprecated[/\\]",
			"^autosave[/\\]undo[/\\]",
		},
		hidden = true,
		no_ignore = true,
	}
end

_G.telescope_live_grep = function()
	require("telescope.builtin").live_grep(options())
end
_G.telescope_find_files = function()
	require("telescope.builtin").find_files(options())
end
_G.telescope_find_snippets = function()
	local snippets = config.path.snippets
	require("telescope.builtin").find_files({ cwd = snippets, search_dirs = { snippets } })
end

vim.keymap.set("n", "tg", telescope_live_grep, { silent = true })
vim.keymap.set("n", "tf", telescope_find_files, { silent = true })
vim.keymap.set("n", "ts", telescope_find_snippets, { silent = true })

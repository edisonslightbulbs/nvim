-- print("-- setting up nvim-tree")

local status, nvim_tree = pcall(require, "nvim-tree")
if not status then
	print("-- something went wrong while setting up nvim-tree!")
	return
end

local function on_attach(bufnr)
	local api = require("nvim-tree.api")

	local function opts(desc)
		return { desc = "nvim-tree: " .. desc, buffer = bufnr, noremap = true, silent = true, nowait = true }
	end

	-- default mappings (recommended by nvim-tree docs)
	api.config.mappings.default_on_attach(bufnr)

	-- custom mappings
	vim.keymap.set("n", "a", api.fs.create, opts("Create"))
	vim.keymap.set("n", "B", api.tree.toggle_no_buffer_filter, opts("Toggle No Buffer"))
	vim.keymap.set("n", "C", api.tree.toggle_git_clean_filter, opts("Toggle Git Clean"))
	vim.keymap.set("n", "F", api.live_filter.clear, opts("Clean Filter"))
	vim.keymap.set("n", "f", api.live_filter.start, opts("Filter"))
	vim.keymap.set("n", "H", api.tree.toggle_hidden_filter, opts("Toggle Dotfiles"))
	vim.keymap.set("n", "I", api.tree.toggle_gitignore_filter, opts("Toggle Git Ignore"))
	vim.keymap.set("n", "U", api.tree.toggle_custom_filter, opts("Toggle Hidden"))
	vim.keymap.set("n", "W", api.tree.collapse_all, opts("Collapse"))
end

nvim_tree.setup({
	on_attach = on_attach,
	hijack_unnamed_buffer_when_opening = true,
	view = {
		number = true,
		relativenumber = true,
		adaptive_size = false,
	},
	renderer = {
		group_empty = true,
		icons = {
			glyphs = {
				default = "",
				symlink = "",
				folder = {
					arrow_closed = "",
					arrow_open = "",
					default = "",
					open = "",
					empty = "",
					empty_open = "",
					symlink = "",
					symlink_open = "",
				},
				git = {
					unstaged = "",
					staged = "",
					unmerged = "",
					renamed = "",
					untracked = "",
					deleted = "",
					ignored = "",
				},
			},
		},
	},
	update_focused_file = {
		enable = false,
		update_root = false,
		ignore_list = {},
	},
	filters = {
		dotfiles = false,
		--exclude = {},
		custom = { "autoload", "spell", ".py.lock", "pyrightconfig.json" },
	},
	git = {
		enable = false,
		ignore = false,
		timeout = 1,
	},
	filesystem_watchers = {
		enable = true,
		ignore_dirs = function(path)
			path = "/" .. path:gsub("\\", "/"):lower():gsub("^/+", ""):gsub("/+$", "") .. "/"

			return path:find("/.venv/", 1, true) ~= nil
				or path:find("/node_modules/", 1, true) ~= nil
				or path:find("/__pycache__/", 1, true) ~= nil
				or path:find("/.git/", 1, true) ~= nil
				or path:find("/notes/workday/", 1, true) ~= nil
				or path:find("/appdata/local/temp/", 1, true) ~= nil
				or path:find("/tmp/", 1, true) ~= nil
		end,
	},
})

local map = vim.api.nvim_set_keymap
local opts = { noremap = true, silent = true }
map("n", "<leader><Space>", ":NvimTreeToggle<CR>", opts)

_G.to_workdir = function(args)
	local dir = args ~= nil and args ~= "" and vim.fn.fnamemodify(args, ":p") or config.path.cwd()
	if vim.fn.isdirectory(dir) ~= 1 then
		vim.notify("Not a directory: " .. dir, vim.log.levels.ERROR)
		return
	end
	local api = require("nvim-tree.api")
	api.tree.close()
	vim.api.nvim_set_current_dir(dir)
	api.tree.open({ path = dir })
	print(dir)
end

vim.api.nvim_create_user_command("Cwd", function(opts)
	_G.to_workdir(opts.args)
end, { nargs = "?", complete = "dir", desc = "Set working directory and open file tree" })

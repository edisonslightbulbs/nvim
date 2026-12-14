local settings = {
	-- file handling
	autoread = true, -- auto read ext. modified files
	backup = false, -- create backup files
	writebackup = false, -- create backup before writing a file
	swapfile = false, -- create swap files
	shada = "", -- create swap files
	encoding = "utf-8", -- encoding
	fileencoding = "utf-8", -- encoding for written files

	-- ignore patterns
	wildignore = "*.swp,*.bak,*.pyc,*.class,*.metainfo,*.lock",

	-- windowing
	previewheight = 5, -- preview-window height
	splitright = true, -- split right

	-- editing
	smartindent = true, -- smart auto-indenting for c programs
	autoindent = true, -- indent on new line
	expandtab = true, -- use spaces on <Tab>
	cindent = true, -- use c program indent rules
	shiftwidth = 4, -- number of spaces used for indenting
	tabstop = 4, -- number of spaces used on <Tab>

	-- editor
	relativenumber = true, -- enable relative numbers
	signcolumn = "yes", -- show sign column
	cursorline = true, -- enable cursor line
	showtabline = 2, -- show tabs (do I need this?)
	number = true, -- enable numbers
	mouse = "a", -- enable mouse
	wrap = true, -- wrap @ line 80
	foldenable = false, -- disable folding

	-- status line
	laststatus = 2, -- show status
	cmdheight = 3, -- cmd message height
	wildmenu = true, -- use menu for cmd-line completions
	shortmess = "at", -- file messages based on args [a, t]

	-- search
	incsearch = true, -- highlight match while typing
	hlsearch = true, -- enable search highlight
	ignorecase = false, -- ignore case in search patterns

	-- sound
	visualbell = true, -- silence

	-- timeout
	timeoutlen = 1000, -- timeout (ms) for a mapped sequence completions
	ttimeoutlen = 0, -- timeout (ms) on ESC key-press

	-- base colors
	termguicolors = true, -- use gui colors
	colorcolumn = "65,80,120", -- show column highlight @ lines [65, 80, and 120]
	background = "dark", -- background color
}

for k, v in pairs(settings) do
	vim.opt[k] = v
end

-- Remote shells need a terminal clipboard, rather than a local daemon such as
-- lemonade merely being present on PATH.
if vim.env.SSH_TTY and not vim.env.DISPLAY and not vim.env.WAYLAND_DISPLAY and vim.g.clipboard == nil then
	vim.g.clipboard = "osc52"
end
vim.opt.clipboard:append("unnamedplus")
vim.cmd([[ set iskeyword+=-,.,: ]]) -- match selected punctuation in words
vim.opt.whichwrap:append("<,>,[,],h,l")

-- disable netrw
vim.g.loaded_netrw = 1
vim.g.loaded_netrwPlugin = 1

-- Neovim's extension checks may miss Objective-C without a preprocessor line.
-- Leave ambiguous files and the explicit filetype_m override to Neovim.
local objc_declarations = { interface = true, implementation = true, protocol = true }
vim.filetype.add({
	pattern = {
		[".*%.mm?"] = function(path, buf)
			local objc_only = vim.endswith(path, ".m")
			if buf < 0 or (objc_only and vim.g.filetype_m) then
				return
			end
			for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, 100, false)) do
				local declaration = line:match("^%s*@(%a+)%s+[%a_]")
				if objc_declarations[declaration] then
					return objc_only and "objc" or "objcpp"
				end
			end
		end,
	},
})

-- setup undodir
local undodir = vim.fs.joinpath(vim.fn.stdpath("state"), "undo")
vim.fn.mkdir(undodir, "p", 448)
local undo_paths = { undodir }
local old_undodir = vim.fs.joinpath(vim.fn.stdpath("config"), "autosave", "undo")
if vim.fn.isdirectory(old_undodir) == 1 then
	table.insert(undo_paths, old_undodir)
end

vim.opt.undodir = undo_paths
vim.opt.undofile = true

require("custom.spell").setup()
require("custom.auto")
require("custom.hosts")
-- require('custom.theme')

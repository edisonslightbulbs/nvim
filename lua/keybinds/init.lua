local map = vim.api.nvim_set_keymap
local opt = { noremap = true, silent = false }
local opts = { noremap = true, silent = true }

-- leader
vim.g.mapleader = ";"

-- source
map("n", "<space>5", ':source % | echo bufname() "sourced successfully"<CR>', opt)

-- markdown
map("n", "<leader>mr", ":RenderMarkdown toggle<CR>", opts) -- markdown render

-- packages
vim.keymap.set("n", "<leader>pu", config.packages.update, { desc = "Refresh formatters and parsers" })
vim.keymap.set({ "n", "x" }, "<leader>i", ":Format<CR>", opts)

function _G.toggle_toggleterm_float()
	local cwd
	if vim.bo.buftype ~= "terminal" then
		local filename = vim.api.nvim_buf_get_name(0)
		cwd = filename ~= "" and vim.fs.dirname(filename) or vim.fn.getcwd()
	end
	-- Keep the directory out of the Ex command line.
	require("toggleterm").toggle(1, nil, cwd, "float")
end

vim.keymap.set({ "n", "i", "x", "s", "o", "c" }, "<c-o>", _G.toggle_toggleterm_float, opts)
map("t", "<c-o>", [[<C-\><C-n><cmd>lua toggle_toggleterm_float()<CR>]], opts)

-- yanking
map("", "<leader><ENTER>", '"k', opts) -- yank into k (all modes)

-- searching
map("n", "<leader>;", ";", opts) -- repeat find-in-line
map("n", "<leader>c", ':let @/=""<CR>', opts) -- clear search highlight
map("n", "#", ":keepjumps normal! mi*`i<CR>", opts) -- search while preserving position

-- window managing
map("n", "<leader>q", ":q!<CR>", opts) -- quit window

map("n", "+", ":vertical resize +25<CR>", opts) -- re-size v-window +25
map("n", "_", ":vertical resize -25<CR>", opts) -- re-size v-window -25
map("n", "[", ":horizontal resize +25<CR>", opts) -- re-size h-window +25
map("n", "]", ":horizontal resize -25<CR>", opts) -- re-size h-window -25

-- window navigation
map("n", "<C-J>", "<C-W><C-J>", opts) -- to bottom window
map("n", "<C-K>", "<C-W><C-K>", opts) -- to top window
map("n", "<C-H>", "<C-W><C-H>", opts) -- to left window
map("n", "<C-L>", "<C-W><C-L>", opts) -- to right window

map("n", "<C-f>", "<C-f>zz", opts) -- forward page scroll
map("n", "<C-b>", "<C-b>zz", opts) -- backward page scroll

-- use :v instead of :vertical
vim.cmd("cnoreabbrev v vertical Git log")

require("keybinds.buffer")
require("keybinds.replace")
require("keybinds.numberline")

-- force Neovim to handle CTRL-V as Visual Block mode in both Normal and Visual modes
-- vim.api.nvim_set_keymap('n', '<C-v>', '<C-v>', { noremap = true, silent = true })
-- vim.api.nvim_set_keymap('x', '<C-v>', '<C-v>', { noremap = true, silent = true })

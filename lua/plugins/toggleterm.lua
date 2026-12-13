-- print("-- setting up toggleterm")

local status, toggleterm = pcall(require, "toggleterm")
if not status then
	print("-- something went wrong while setting up toggleterm!")
	return
end

local function ensure_toggleterm_cursor_shape()
	local gc = vim.o.guicursor
	if not gc or gc == "" then
		-- If cursor styling is disabled globally, don't override it.
		return
	end

	-- Remove any existing terminal-mode cursor setting, then enforce a bar.
	gc = gc:gsub(",?t:[^,]*", "")
	vim.o.guicursor = gc .. ",t:ver25"
end

ensure_toggleterm_cursor_shape()

local function is_windows()
	return vim.loop.os_uname().sysname == "Windows_NT"
end

local function zsh_term()
	if is_windows() then
		return vim.o.shell
	end

	if vim.fn.executable("zsh") == 1 then
		return "zsh"
	end

	return vim.o.shell
end

function _G.toggle_toggleterm_float()
	local cwd
	if vim.bo.buftype ~= "terminal" then
		local filename = vim.api.nvim_buf_get_name(0)
		cwd = filename ~= "" and vim.fs.dirname(filename) or vim.fn.getcwd()
	end
	-- Pass the directory as data, not an Ex-command string containing user paths.
	toggleterm.toggle(1, nil, cwd, "float")
end

-- Ctrl-O toggles open/close from any editor mode (including insert)
vim.keymap.set({ "n", "i", "v", "x", "s", "o" }, "<c-o>", function()
	_G.toggle_toggleterm_float()
end, { noremap = true, silent = true })

-- Ctrl-O toggles open/close even from command-line mode
vim.keymap.set("c", "<c-o>", function()
	_G.toggle_toggleterm_float()
end, { noremap = true, silent = true })

-- Ctrl-O toggles open/close from terminal-mode as well.
-- Neovim requires leaving terminal-mode (<C-\><C-n>) before running commands.
vim.keymap.set("t", "<c-o>", [[<C-\><C-n><cmd>lua toggle_toggleterm_float()<CR>]], { noremap = true, silent = true })

-- ToggleTerm mouse + clipboard:
-- Neovim must own the mouse to keep selection bounded to the floating window.
-- Provide fast copy-to-clipboard from visual selection inside ToggleTerm.

local managed_buffers = {}
local mouse_buffer
local saved_mouse

local function restore_mouse(bufnr)
	if mouse_buffer == bufnr then
		vim.o.mouse = saved_mouse
		mouse_buffer, saved_mouse = nil, nil
	end
end

local function activate_terminal(bufnr)
	if mouse_buffer ~= bufnr then
		if mouse_buffer then
			restore_mouse(mouse_buffer)
		end
		mouse_buffer, saved_mouse = bufnr, vim.o.mouse
	end
	vim.o.mouse = "a"
	vim.wo.wrap = false
end

local function copy_visual_to_clipboard(join_lines)
	-- Native yanking handles current marks, UTF-8, linewise and block selections.
	vim.cmd.normal({ args = { '"+y' }, bang = true })
	if join_lines then
		vim.fn.setreg("+", (vim.fn.getreg("+"):gsub("\n", "")), "v")
	end
	vim.cmd("startinsert")
end

local augroup_toggleterm_mouse = vim.api.nvim_create_augroup("ToggleTermMouseClipboard", { clear = true })

vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
	group = augroup_toggleterm_mouse,
	callback = function(args)
		if managed_buffers[args.buf] then
			activate_terminal(args.buf)
		elseif mouse_buffer then
			restore_mouse(mouse_buffer)
		end
	end,
})

vim.api.nvim_create_autocmd("BufLeave", {
	group = augroup_toggleterm_mouse,
	callback = function(args)
		restore_mouse(args.buf)
	end,
})

vim.api.nvim_create_autocmd("BufWipeout", {
	group = augroup_toggleterm_mouse,
	callback = function(args)
		restore_mouse(args.buf)
		managed_buffers[args.buf] = nil
	end,
})

-- Terminals inherit the chosen shell. Project commands use explicit `uv run`.
toggleterm.setup({
	shell = zsh_term(),
	direction = "float",
	hide_numbers = false,
	close_on_exit = false,
	start_in_insert = true,
	-- We own Ctrl-O mappings explicitly, so keep these off.
	insert_mappings = false,
	terminal_mappings = false,
	autochdir = false,
	auto_scroll = false,
	float_opts = {
		border = "curved",
		width = function()
			return math.floor(vim.o.columns * 0.75)
		end,
		height = function()
			return math.floor(vim.o.lines * 0.75)
		end,
	},
	on_create = function(term)
		-- The spawn hook identifies actual ToggleTerm jobs, independent of
		-- the shell marker or a vanilla terminal's path.
		managed_buffers[term.bufnr] = true
		local options = { buffer = term.bufnr, noremap = true, silent = true }
		vim.keymap.set("x", "y", function()
			copy_visual_to_clipboard(false)
		end, options)
		vim.keymap.set("x", "Y", function()
			copy_visual_to_clipboard(true)
		end, options)
	end,
	on_open = function(term)
		-- A fresh float can already be focused before on_create registers it.
		if managed_buffers[term.bufnr] and vim.api.nvim_get_current_buf() == term.bufnr then
			activate_terminal(term.bufnr)
		end
	end,
})

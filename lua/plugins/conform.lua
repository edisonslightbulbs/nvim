local status, conform = pcall(require, "conform")
if not status then
	print("-- something went wrong while setting up conform!")
	return
end

local python_tools = require("custom.python")
local mason_command = require("plugins.mason_command")
local private_tools = {
	autopep8 = "autopep8",
	clang_format = "clang-format",
	cmake_format = "cmake-format",
}

local clang_args = { "-style=file:" .. config.clang.path, "--assume-filename", "$FILENAME" }
local formatters = {
	autopep8 = {
		prepend_args = { "--aggressive", "--aggressive", "--max-line-length=120" },
		exit_codes = { 0 },
	},
	clang_format = {
		inherit = false,
		args = clang_args,
		stdin = true,
		range_args = function(_, ctx)
			local start_offset, end_offset = require("conform.util").get_offsets_from_range(ctx.buf, ctx.range)
			return vim.list_extend(
				vim.deepcopy(clang_args),
				{ "--offset", tostring(start_offset), "--length", tostring(end_offset - start_offset) }
			)
		end,
		exit_codes = { 0 },
	},
	cmake_format = {
		prepend_args = { "-c", config.cmake.path, "--" },
		exit_codes = { 0 },
	},
	latexindent = {
		prepend_args = { "-g", vim.fn.has("win32") == 1 and "NUL" or "/dev/null" },
	},
	jq = {
		command = "jq",
		-- The identity filter pretty-prints JSON. -S sorts keys for stable output.
		args = { "-S", "." },
		stdin = true,
		exit_codes = { 0 },
	},
}

for formatter, tool in pairs(private_tools) do
	-- Availability queries stay read-only. :Format provisions the selected tool.
	formatters[formatter].command = function()
		return python_tools.installed(tool) or ""
	end
	formatters[formatter].env = function()
		return python_tools.tool_env()
	end
end
if python_tools.is_windows() then
	for _, name in ipairs({ "stylua", "yamlfmt", "latexindent" }) do
		formatters[name] = formatters[name] or {}
		formatters[name].command = function()
			local command = mason_command.windows(name, name)
			return command and command[1] or ""
		end
	end
end

conform.setup({
	formatters_by_ft = {
		python = { "autopep8" },
		lua = { "stylua" },
		cpp = { "clang_format" },
		c = { "clang_format" },
		objc = { "clang_format" },
		objcpp = { "clang_format" },
		cmake = { "cmake_format" },
		tex = { "latexindent" },
		plaintex = { "latexindent" },
		yaml = { "yamlfmt" },
		json = { "jq" },
	},

	formatters = formatters,
})

vim.api.nvim_create_user_command("Format", function(args)
	local buf = vim.api.nvim_get_current_buf()
	local names = conform.list_formatters_for_buffer(buf)
	for _, name in ipairs(names) do
		local tool = private_tools[name]
		if tool then
			local executable, err = python_tools.ensure(tool)
			if not executable then
				vim.notify("Format: " .. err, vim.log.levels.ERROR)
				return
			end
		end
	end
	if not vim.api.nvim_buf_is_loaded(buf) then
		return
	end
	local range = nil
	if args.range > 0 then
		local end_line = vim.api.nvim_buf_get_lines(buf, args.line2 - 1, args.line2, false)[1]
		if not end_line then
			return
		end
		range = {
			start = { args.line1, 0 },
			["end"] = { args.line2, end_line:len() },
		}
	end
	conform.format({
		bufnr = buf,
		formatters = names,
		async = false,
		timeout_ms = 5000,
		lsp_format = "fallback",
		range = range,
	})
end, { range = true })

local map = vim.api.nvim_set_keymap
local opts = { noremap = true, silent = true }

map("n", "<leader>i", ":Format<CR>", opts)
map("x", "<leader>i", ":Format<CR>", opts)

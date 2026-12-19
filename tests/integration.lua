assert(vim.env.NEOVIM_NO_PROVISION == "1", "Run with tests/run.lua and an isolated profile")
local python_tools = require("custom.python")
local unavailable = {}
for _, tool in ipairs(python_tools.tool_keys()) do
	if not python_tools.installed(tool) then
		table.insert(unavailable, tool)
	end
end
assert(#unavailable == 0, "Install private tools in the test profile: " .. table.concat(unavailable, ", "))

local fixture = vim.fn.tempname()
local windows = vim.fn.has("win32") == 1
local root = vim.fs.joinpath(fixture, windows and "project with spaces & unicode β" or "project | literal")
vim.fn.mkdir(root .. "/.git", "p")
local old_notify = vim.notify
local errors, failures, passed = {}, {}, 0
vim.notify = function(message, level)
	if level == vim.log.levels.ERROR then
		table.insert(errors, tostring(message))
	end
end
vim.o.hidden = true
vim.o.undofile = false
local function test(name, fn)
	errors = {}
	local ok, err = xpcall(fn, debug.traceback)
	if #errors > 0 then
		ok, err = false, table.concat(errors, "\n")
	end
	if ok then
		passed = passed + 1
		print("PASS " .. name)
	else
		table.insert(failures, name)
		print("FAIL " .. name .. ": " .. tostring(err))
	end
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) then
			vim.bo[buf].modified = false
		end
	end
end
local function open(name, lines)
	vim.fn.writefile(lines, root .. "/" .. name)
	vim.cmd.edit(vim.fn.fnameescape(root .. "/" .. name))
	return vim.api.nvim_get_current_buf()
end
local function attached(buf, name)
	assert(
		vim.wait(20000, function()
			for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
				if client.name == name and client.initialized then
					return true
				end
			end
			return false
		end, 50),
		name .. " failed to initialize"
	)
end

test("Python provider runs in the private environment", function()
	local expected = require("custom.python").installed("provider")
	assert(expected, "Provision with :UvToolsInstall provider first")
	local actual = vim.fn.py3eval('__import__("sys").executable')
	assert(assert(vim.uv.fs_realpath(actual)) == assert(vim.uv.fs_realpath(expected)), actual)
end)
local project_python
test("project Python requires trust before interpreter validation", function()
	local tools = require("custom.python")
	local python = assert(tools.installed("provider"))
	local result = vim.fn.system({ python, "-I", "-m", "venv", "--without-pip", root .. "/.venv" })
	assert(vim.v.shell_error == 0, result)
	local confirm, jobstart = vim.fn.confirm, vim.fn.jobstart
	local started = false
	vim.fn.confirm = function()
		return 1
	end
	vim.fn.jobstart = function()
		started = true
		error("An untrusted project tried to execute Python")
	end
	local denied, interpreter, reason = pcall(tools.project_python, root)
	vim.fn.confirm, vim.fn.jobstart = confirm, jobstart
	assert(denied and not interpreter and not started and reason:find("Trust", 1, true), reason)

	vim.fn.confirm = function(question, _, default)
		assert(question:find(vim.uv.fs_realpath(root), 1, true), question)
		assert(default == 1)
		return 2
	end
	local ok, trusted, err = pcall(tools.trust_project, root)
	vim.fn.confirm = confirm
	assert(ok and trusted, err or trusted)
	project_python = assert(tools.project_python(root))
end)

local expected_tools = vim.fs.joinpath(vim.fn.stdpath("data"), "uv-tools", "tools")
test("a formatter subprocess receives the private UV environment", function()
	assert(project_python, "The fixture Python project did not receive trust")
	local provider = assert(require("custom.python").installed("provider"))
	local conform = require("conform")
	local original = conform.formatters.autopep8
	local inherited_path, inherited_uv = vim.env.PYTHONPATH, vim.env.UV_TOOL_DIR
	local buf = open("environment.py", { "# Observe the formatter environment" })
	local ok, err = pcall(function()
		vim.env.PYTHONPATH = root
		vim.env.UV_TOOL_DIR = root
		conform.formatters.autopep8 = {
			inherit = false,
			command = provider,
			env = original.env,
			args = {
				"-I",
				"-c",
				[[
import json, os
print(json.dumps({key: os.environ.get(key) for key in ("UV_TOOL_DIR", "PYTHONPATH", "PYTHONNOUSERSITE")}))
]],
			},
			stdin = true,
		}
		vim.cmd.Format()
		local env = vim.json.decode(vim.api.nvim_buf_get_lines(buf, 0, 1, true)[1])
		assert(vim.fs.normalize(env.UV_TOOL_DIR) == expected_tools)
		assert(env.PYTHONPATH == "" or env.PYTHONPATH == vim.NIL)
		assert(env.PYTHONNOUSERSITE == "1")
	end)
	conform.formatters.autopep8 = original
	vim.env.PYTHONPATH, vim.env.UV_TOOL_DIR = inherited_path, inherited_uv
	assert(ok, err)
end)
local clang_file = vim.fs.joinpath(root, "sample.cpp")
local release = vim.fs.joinpath(root, "build", "Release")
vim.fn.mkdir(release, "p")
vim.fn.writefile({
	vim.json.encode({
		{
			file = clang_file,
			directory = root,
			arguments = { "clang++", "-DNVIM_DB_FIXTURE=17", "-c", clang_file },
		},
	}),
}, vim.fs.joinpath(release, "compile_commands.json"))
local language_cases = {
	{ "sample.py", { "x=  1" }, "pyright" },
	{
		"sample.cpp",
		{
			"#if NVIM_DB_FIXTURE == 17",
			'static_assert(false, "database flag observed");',
			"#else",
			'static_assert(false, "database flag missing");',
			"#endif",
		},
		"clangd",
	},
	{ "sample.lua", { "local x=1" }, "lua_ls" },
	{ "sample.json", { '{"z":1,"a":2}' }, "jsonls" },
	{ "CMakeLists.txt", { "cmake_minimum_required(VERSION 3.20)", "project( Test )" }, "cmake" },
	{ "sample.tex", { "\\documentclass{article}", "\\begin{document}", "hello", "\\end{document}" }, "texlab" },
}
for _, case in ipairs(language_cases) do
	test("language server initializes: " .. case[3], function()
		local name = case[3]
		if name == "pyright" then
			assert(project_python, "The fixture Python project did not receive trust")
		end
		local system = vim.system
		local process, environment
		if name == "cmake" then
			local executable = assert(require("custom.python").installed("cmake-language-server"))
			vim.system = function(cmd, opts, on_exit)
				local started = system(cmd, opts, on_exit)
				if cmd[1] == executable then
					process, environment = started, opts.env
				end
				return started
			end
		end
		local buf
		local ok, err = pcall(function()
			buf = open(case[1], case[2])
			attached(buf, name)
		end)
		vim.system = system
		assert(ok, err)
		if name == "pyright" then
			local client = vim.lsp.get_clients({ bufnr = buf, name = "pyright" })[1]
			assert(client.config.settings.python.pythonPath == project_python)
			vim.api.nvim_exec_autocmds("InsertEnter", { buffer = buf })
			local found = false
			for _, source in pairs(require("cmp").core.sources) do
				if source.name == "nvim_lsp" then
					found = true
				end
			end
			assert(found, "LSP completion source did not register")
		elseif name == "clangd" then
			assert(
				vim.wait(10000, function()
					return vim.iter(vim.diagnostic.get(buf)):any(function(diagnostic)
						return diagnostic.message:find("database flag observed", 1, true) ~= nil
					end)
				end, 50),
				"clangd did not use the project Release database flag"
			)
		elseif name == "cmake" then
			assert(process and environment, "The CMake LSP did not launch its private executable")
			assert(vim.fs.normalize(environment.UV_TOOL_DIR) == expected_tools)
			local client = assert(vim.lsp.get_clients({ bufnr = buf, name = name })[1])
			local response = assert(client:request_sync("textDocument/completion", {
				textDocument = vim.lsp.util.make_text_document_params(buf),
				position = { line = 0, character = 7 },
			}, 10000, buf))
			assert(not response.err, vim.inspect(response.err))
			assert(
				vim.iter(response.result.items):any(function(item)
					return item.label == "cmake_minimum_required"
				end),
				"CMake did not supply built-in command completion"
			)
			if vim.uv.os_uname().sysname == "Linux" then
				local proc = assert(io.open("/proc/" .. process.pid .. "/environ", "rb"))
				local inherited = proc:read("*a")
				proc:close()
				assert(
					inherited:find("\0UV_TOOL_DIR=" .. expected_tools .. "\0", 1, true)
						or vim.startswith(inherited, "UV_TOOL_DIR=" .. expected_tools .. "\0")
				)
			end
		end
		local lang = vim.treesitter.language.get_lang(vim.bo[buf].filetype)
		if case[3] ~= "texlab" then
			assert(vim.treesitter.get_parser(buf, lang):parse()[1], "Parser failed: " .. tostring(lang))
		end
	end)
end
local formatting_cases = {
	{ "format.py", { "x=  1" }, "x = 1" },
	{ "format.cpp", { "int main(){return 0;}" }, "int main()" },
	{ "format.c", { "int main(){return 0;}" }, "int main()" },
	{ "format.m", { "@interface Sample", "-(void)call;", "@end" }, "- (void)call;" },
	{ "format.mm", { "@interface Sample", "-(void)call;", "@end" }, "- (void)call;" },
	{ "format.lua", { "local x=1" }, "local x = 1" },
	{ "format.yaml", { "key:    value" }, "key: value" },
	{ "format.json", { '{"z":1,"a":2}' }, '"a": 2' },
	{ "format.cmake", { "set( MY_VAR    a b c )" }, "set(MY_VAR" },
	{ "format.tex", { "\\begin{itemize}", "\\item hello", "\\end{itemize}" }, "\t\\item hello" },
}
for _, case in ipairs(formatting_cases) do
	test("real formatting: " .. case[1], function()
		if case[1] == "format.py" then
			assert(project_python, "The fixture Python project did not receive trust")
		end
		local buf = open(case[1], case[2])
		vim.cmd.Format()
		vim.wait(100)
		local output = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
		assert(output:find(case[3], 1, true), "Unexpected output: " .. output)
		assert(output ~= table.concat(case[2], "\n"), "Formatter did not change the sample")
	end)
end
test("range formatting preserves Python outside the selection", function()
	assert(project_python, "The fixture Python project did not receive trust")
	local buf = open("range.py", { "x=  1", "", "y=  2" })
	vim.cmd("1,1Format")
	assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "x = 1", "", "y=  2" }))
end)
test("range formatting preserves C++ outside the selection", function()
	local buf = open("range.cpp", { "int one(){return 1;}", "", "int two(){return 2;}" })
	vim.cmd("1,1Format")
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	assert(lines[#lines] == "int two(){return 2;}")
	assert(lines[1]:find("int one()", 1, true))
end)
test("JSONC formatting preserves comments", function()
	local buf = open("format.jsonc", { "{", "// comment", '"key":1', "}" })
	attached(buf, "jsonls")
	vim.cmd.Format()
	local output = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
	assert(output:find("// comment", 1, true))
	assert(output:find('"key": 1', 1, true))
end)
test("terminal clipboard uses live UTF-8 selections", function()
	local previous = vim.g.clipboard
	local previous_mouse = vim.o.mouse
	local shell_flags = vim.o.shellcmdflag
	local copied = {}
	vim.g.clipboard = {
		name = "test clipboard",
		cache_enabled = 0,
		copy = {
			["+"] = function(lines, kind)
				copied = { lines, kind }
			end,
			["*"] = function(lines, kind)
				copied = { lines, kind }
			end,
		},
		paste = {
			["+"] = function()
				return copied
			end,
			["*"] = function()
				return copied
			end,
		},
	}
	vim.g.loaded_clipboard_provider = nil
	vim.cmd("runtime autoload/provider/clipboard.vim")
	local term = require("toggleterm.terminal").Terminal:new({
		cmd = windows and [[chcp 65001 >nul & node -e "console.log('alpha \u03b2eta gamma')"]]
			or "printf 'alpha βeta gamma\\n'; sleep 10",
		direction = "float",
		close_on_exit = false,
	})
	local ok, err = pcall(function()
		if windows then
			vim.o.shellcmdflag = "/d /s /c"
		end
		vim.o.mouse = "n"
		term:open()
		assert(vim.o.mouse == "a" and not vim.wo.wrap)
		local callback, row
		local found = vim.wait(5000, function()
			for i, line in ipairs(vim.api.nvim_buf_get_lines(term.bufnr, 0, -1, false)) do
				if line:find("alpha βeta gamma", 1, true) then
					row = i
					return true
				end
			end
		end, 20)
		assert(found, vim.inspect(vim.api.nvim_buf_get_lines(term.bufnr, 0, -1, false)))
		vim.cmd.stopinsert()
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(term.bufnr, "x")) do
			if map.lhs == "y" then
				callback = map.callback
			end
		end
		assert(callback, "Terminal clipboard mapping is missing")
		vim.api.nvim_win_set_cursor(0, { row, 6 })
		vim.cmd.normal({ args = { "v3l" }, bang = true })
		callback()
		assert(copied[1][1] == "βeta")
	end)
	if term.job_id then
		vim.fn.jobstop(term.job_id)
	end
	term:close()
	local restored_mouse = vim.o.mouse
	vim.o.mouse = previous_mouse
	vim.o.shellcmdflag = shell_flags
	vim.g.clipboard = previous
	vim.g.loaded_clipboard_provider = nil
	vim.cmd("runtime autoload/provider/clipboard.vim")
	assert(ok, err)
	assert(restored_mouse == "n")
end)
test("only registered terminals get the custom mappings", function()
	local shell, shellcmdflag, mouse = vim.o.shell, vim.o.shellcmdflag, vim.o.mouse
	local windows = vim.fn.has("win32") == 1
	local marker_directory = root .. "/plain#toggleterm#1"
	vim.fn.mkdir(marker_directory, "p")
	local term, plain_job
	local ok, err = pcall(function()
		if windows then
			vim.o.shell, vim.o.shellcmdflag = vim.fn.exepath("cmd.exe"), "/s /c"
		end
		local command = windows and "set /p awaiting=" or "sleep 10"
		vim.o.mouse = "n"
		term = require("toggleterm.terminal").Terminal:new({ cmd = command, direction = "float" })
		term:open()
		assert(vim.o.mouse == "a" and not vim.wo.wrap)
		assert(vim.iter(vim.api.nvim_buf_get_keymap(term.bufnr, "x")):any(function(map)
			return map.lhs == "Y"
		end))
		term:close()
		assert(vim.o.mouse == "n")

		vim.cmd.enew()
		local plain = vim.api.nvim_get_current_buf()
		plain_job = vim.fn.jobstart(command, { term = true, cwd = marker_directory })
		assert(plain_job > 0)
		assert(vim.o.mouse == "n")
		assert(not vim.iter(vim.api.nvim_buf_get_keymap(plain, "x")):any(function(map)
			return map.lhs == "Y"
		end))
	end)
	if term and term.job_id then
		vim.fn.jobstop(term.job_id)
		term:close()
	end
	if plain_job and plain_job > 0 then
		vim.fn.jobstop(plain_job)
	end
	vim.o.shell, vim.o.shellcmdflag, vim.o.mouse = shell, shellcmdflag, mouse
	assert(ok, err)
end)
test("Markdown rendering and custom snippets load", function()
	local buf = open("sample.md", { "# Heading", "", "```lua", "local x = 1", "```" })
	require("lazy").load({ plugins = { "render-markdown.nvim" } })
	require("render-markdown").enable()
	assert(vim.treesitter.get_parser(buf, "markdown"):parse()[1])
	local snippets = require("luasnip").get_snippets("markdown")
	assert(
		vim.iter(snippets):any(function(s)
			return s.trigger == "bold"
		end),
		"Custom Markdown snippets missing"
	)
	open("link.md", { "link " })
	vim.api.nvim_win_set_cursor(0, { 1, 4 })
	local expanded = require("luasnip").expand({
		jump_into_func = function(snippet)
			return snippet.insert_nodes[0]
		end,
	})
	assert(expanded, "The Markdown link trigger did not expand")
	assert(vim.fn.getline(1) == "[description](link) ", "The Markdown link trigger must expand the custom snippet")
end)

test("deferred rendering and plugin callbacks", function()
	vim.wait(500)
	local messages = vim.fn.execute("messages")
	assert(
		not messages:match("vim.schedule callback")
			and not messages:match("Decoration provider")
			and not messages:match("Error detected"),
		messages
	)
end)
test("AI selection mappings pass only the selected content", function()
	require("lazy").load({ plugins = { "codecompanion.nvim" } })
	local actions = require("codecompanion.action_palette")
	local companion = require("codecompanion")
	local resolve, chat = actions.resolve, companion.chat
	local captured, route
	actions.resolve = function(item, context)
		captured, route = context, item.opts.alias
	end
	companion.chat = function(opts)
		captured, route = opts.context, "chat"
	end
	local ok, err = pcall(function()
		open("selection.txt", { "xABCy", "pDEFq", "mGHIn" })
		local function select(sequence, key)
			captured, route = nil, nil
			vim.cmd.normal({
				args = { vim.api.nvim_replace_termcodes("<Esc>" .. sequence, true, false, true) },
				bang = true,
			})
			vim.api.nvim_feedkeys(";" .. key, "xt", false)
			assert(captured, "Selection was not passed to the AI action")
		end
		select("ggVj", "ae")
		assert(route == "explain" and vim.deep_equal(captured.lines, { "xABCy", "pDEFq" }))
		select("gg0lv2l", "af")
		assert(route == "fix" and vim.deep_equal(captured.lines, { "ABC" }))
		select("gg0l<C-v>2j2l", "at")
		assert(route == "tests" and vim.deep_equal(captured.lines, { "ABC", "DEF", "GHI" }))
	end)
	actions.resolve, companion.chat = resolve, chat
	assert(ok, err)
end)

for _, client in ipairs(vim.lsp.get_clients()) do
	client:stop(true)
end
vim.wait(300)
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
	if vim.api.nvim_buf_is_loaded(buf) then
		vim.bo[buf].modified = false
	end
end
vim.notify = old_notify
vim.fn.delete(fixture, "rf")
print(string.format("%d passed, %d failed", passed, #failures))
if #failures > 0 then
	vim.cmd("cquit 1")
else
	vim.cmd("qa!")
end

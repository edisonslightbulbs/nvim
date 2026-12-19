assert(vim.env.NEOVIM_NO_PROVISION == "1", "Run with tests/run.lua and an isolated profile")
local root = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(root, "p")
local failures, passed = {}, 0
local original_notify = vim.notify
local errors = {}
vim.notify = function(message, level)
	if level == vim.log.levels.ERROR then
		table.insert(errors, tostring(message))
	end
end
local startup_messages = vim.fn.execute("messages")
local enabled = vim.tbl_keys(vim.lsp._enabled_configs or {})
for _, name in ipairs(enabled) do
	vim.lsp.enable(name, false)
end
vim.o.hidden = true
vim.o.undofile = false

local function eq(actual, expected)
	assert(vim.deep_equal(actual, expected), "expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual))
end
local function edit(name, lines)
	vim.cmd.enew({ bang = true })
	local path = root .. "/" .. name
	if lines then
		vim.fn.writefile(lines, path)
	end
	vim.cmd.edit(vim.fn.fnameescape(path))
	return path, vim.api.nvim_get_current_buf()
end
local function change(lines)
	vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
end
local function event(name, buf)
	vim.api.nvim_exec_autocmds(name, { buffer = buf or 0, modeline = false })
end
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
		table.insert(failures, name .. ": " .. tostring(err))
		print("FAIL " .. name .. ": " .. tostring(err))
	end
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) then
			vim.bo[buf].modified = false
		end
	end
end

test("startup", function()
	assert(
		not startup_messages:match("Error detected") and not startup_messages:match("Failed to run"),
		startup_messages
	)
end)
test("Objective-C detection preserves native handling of ambiguous extensions", function()
	edit("sample.m", { "% MATLAB comment", "x = 1;" })
	eq(vim.bo.filetype, "matlab")
	edit("manual.mm", { ".H 1 Example", "Manual text" })
	eq(vim.bo.filetype, "nroff")
end)
test("curated spelling is available without making its source editable", function()
	edit("spell.txt", { "nvimpersonalfixtureword" })
	local path = vim.fs.joinpath(vim.fn.stdpath("config"), "spell", "spellings.utf-8.add")
	local source = vim.fn.readfile(path, "b")
	local spellfile, spelllang = vim.opt_local.spellfile:get(), vim.opt_local.spelllang:get()
	eq(spellfile, { vim.fs.joinpath(vim.fn.stdpath("state"), "spell", "local.utf-8.add") })
	local ok, err = pcall(function()
		for _, language in ipairs({ "en_us", "de_de" }) do
			vim.opt_local.spelllang = { language }
			eq(vim.fn.spellbadword("Nyaradzo")[1], "")
		end
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		vim.cmd("silent! normal! 2zg")
		eq(vim.fn.readfile(path, "b"), source)
		vim.cmd("normal! zg")
		assert(vim.fn.filereadable(spellfile[1]) == 1)
		assert(vim.tbl_contains(vim.fn.readfile(spellfile[1]), "nvimpersonalfixtureword"))
	end)
	vim.opt_local.spelllang = spelllang
	assert(ok, err)
end)
test("all configured language servers enabled", function()
	for _, name in ipairs({ "clangd", "pyright", "lua_ls", "jsonls", "texlab", "cmake" }) do
		assert(vim.tbl_contains(enabled, name), name .. " is disabled")
	end
end)
test("Neoconf displays the current project's settings", function()
	local project = root .. "/neoconf project"
	vim.fn.mkdir(project, "p")
	vim.fn.writefile({ '{"bootstrap_fixture":true}' }, project .. "/.neoconf.json")
	vim.cmd.edit(vim.fn.fnameescape(project .. "/source.txt"))
	local parent = vim.api.nvim_get_current_win()
	vim.cmd.Neoconf("show")
	local popup = vim.api.nvim_get_current_win()
	local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
	if popup ~= parent then
		vim.api.nvim_set_current_win(parent)
	end
	assert(popup ~= parent and text:find("bootstrap_fixture = true", 1, true), text)
end)
test("completion sources installed and registered", function()
	local sources = {}
	for _, source in pairs(require("cmp").core.sources) do
		sources[source.name] = true
	end
	-- nvim_lsp registers per attached client, exercised in integration.lua.
	for _, name in ipairs({ "path", "buffer", "nvim_lua", "luasnip" }) do
		assert(sources[name], name)
	end
end)
test("LuaSnip's pinned native regex matches repeatedly", function()
	local compile = assert(require("luasnip.util.jsregexp"), "Could not load LuaSnip's native regex")
	local match = assert(compile("c(at)", "g"))
	eq(#match("cat dog cat"), 2)
	eq(#match("dog"), 0)
end)
test("safe save uses current buffer by default", function()
	local path = edit("save.txt", { "before" })
	change({ "after" })
	assert(config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "after" })
	assert(not vim.bo.modified)
end)
test("guarded writes leave compressed targets to their native write hooks", function()
	local path, buf = edit("compressed.gz")
	assert(vim.fn.exists("#gzip#BufWritePost#*.gz") == 1)
	change({ "this must remain an unsaved draft" })
	vim.api.nvim_exec_autocmds("WinLeave", { buffer = buf, modeline = false })
	assert(not config.buffer.safe_update())
	assert(vim.bo[buf].modified)
	eq(vim.fn.filereadable(path), 0)
end)
test("external edits block autosave after checktime", function()
	local path, buf = edit("conflict.txt", { "original" })
	change({ "local edit" })
	vim.fn.writefile({ "external replacement" }, path)
	vim.cmd.checktime()
	event("FileChangedShellPost", buf)
	assert(config.buffer.disk_changed())
	assert(not config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "external replacement" })
	eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "local edit" })
end)
test("new files cannot overwrite an external creation", function()
	local path = edit("new.txt")
	change({ "local new file" })
	vim.fn.writefile({ "created externally" }, path)
	assert(config.buffer.disk_changed())
	assert(not config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "created externally" })
end)
test("deleted files are not silently recreated", function()
	local path = edit("deleted.txt", { "original" })
	vim.fn.delete(path)
	vim.cmd.checktime()
	event("CursorHold")
	change({ "local edit" })
	assert(not config.buffer.safe_update())
	eq(vim.fn.filereadable(path), 0)
end)
test("touching unchanged contents still allows save", function()
	local path = edit("touch.txt", { "original" })
	change({ "local edit" })
	assert((vim.uv or vim.loop).fs_utime(path, 1000, 1000))
	assert(config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "local edit" })
end)
test("same-size external edits with preserved timestamps block saving", function()
	local path = edit("same-stamp.txt", { "original" })
	local uv = vim.uv or vim.loop
	local stat = uv.fs_stat(path)
	change({ "local" })
	vim.fn.writefile({ "external" }, path)
	assert(uv.fs_utime(path, stat.atime.sec + stat.atime.nsec / 1e9, stat.mtime.sec + stat.mtime.nsec / 1e9))
	assert(not config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "external" })
end)
test("clean polling does not adopt external bytes at the same timestamp", function()
	local path = root .. "/clean-same-stamp.txt"
	local uv = vim.uv or vim.loop
	local timestamp = 1000000000
	vim.fn.writefile({ "original" }, path)
	assert(uv.fs_utime(path, timestamp, timestamp))
	local initial = assert(uv.fs_stat(path))
	edit("clean-same-stamp.txt")

	vim.fn.writefile({ "external" }, path)
	assert(uv.fs_utime(path, timestamp, timestamp))
	local external = assert(uv.fs_stat(path))
	eq(
		{ external.size, external.ino, external.mode, external.mtime },
		{ initial.size, initial.ino, initial.mode, initial.mtime }
	)
	event("CursorHold")
	eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "original" })

	change({ "local edit" })
	assert(not config.buffer.safe_update())
	assert(vim.bo.modified)
	eq(vim.fn.readfile(path), { "external" })

	vim.cmd.edit({ bang = true })
	eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "external" })
	change({ "after reload" })
	assert(config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "after reload" })
end)
test("renaming authorizes a new target only after confirming absence", function()
	local original = edit("source-name.txt", { "source" })
	local existing = root .. "/existing target.txt"
	vim.fn.writefile({ "external" }, existing)
	vim.api.nvim_cmd({ cmd = "file", args = { existing } }, {})
	change({ "draft" })
	assert(not config.buffer.safe_update())
	eq(vim.fn.readfile(existing), { "external" })
	eq(vim.fn.readfile(original), { "source" })

	local new = root .. "/new target.txt"
	vim.api.nvim_cmd({ cmd = "file", args = { new } }, {})
	assert(config.buffer.safe_update())
	eq(vim.fn.readfile(new), { "draft" })
end)
test("consecutive writes inside an immediate autosave advance the baseline", function()
	local path = edit("immediate-save.txt", { "before" })
	change({ "first save" })
	event("WinLeave")
	eq(vim.fn.readfile(path), { "first save" })
	change({ "second save" })
	event("WinLeave")
	eq(vim.fn.readfile(path), { "second save" })
	assert(not vim.bo.modified)
end)
test("a change during BufWritePre cancels the guarded write", function()
	local path, buf = edit("pre-hook-conflict.txt", { "before" })
	change({ "local edit" })
	vim.api.nvim_create_autocmd("BufWritePre", {
		buffer = buf,
		once = true,
		callback = function()
			vim.fn.writefile({ "pre-hook external edit" }, path)
		end,
	})
	assert(not config.buffer.safe_update())
	assert(vim.bo.modified)
	eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "local edit" })
	eq(vim.fn.readfile(path), { "pre-hook external edit" })
end)
test("writing to a different file cannot rebase the current target", function()
	local path = edit("write-original.txt", { "before" })
	local copy = root .. "/write-copy.txt"
	change({ "local edit" })
	vim.fn.writefile({ "external" }, path)
	vim.api.nvim_cmd({ cmd = "write", args = { copy } }, {})
	eq(vim.fn.readfile(copy), { "local edit" })
	change({ "next edit" })
	assert(not config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "external" })
end)
test("a change after BufWritePost snapshots the saved file remains a conflict", function()
	local path, buf = edit("post-hook-conflict.txt", { "before" })
	change({ "saved content" })
	vim.api.nvim_create_autocmd("BufWritePost", {
		buffer = buf,
		once = true,
		callback = function()
			vim.fn.writefile({ "post-hook external edit" }, path)
		end,
	})
	assert(not config.buffer.safe_update())
	assert(vim.bo.modified)
	eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "saved content" })
	change({ "next edit" })
	assert(not config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "post-hook external edit" })
end)
test("readonly buffers are never forced to save", function()
	local path = edit("readonly.txt", { "original" })
	change({ "local edit" })
	vim.bo.readonly = true
	assert(not config.buffer.safe_update())
	eq(vim.fn.readfile(path), { "original" })
	vim.bo.readonly = false
end)
test("strip cannot overwrite external changes", function()
	local path = edit("strip-conflict.txt", { "before  " })
	change({ "local  " })
	vim.fn.writefile({ "external edit" }, path)
	config.buffer.strip()
	eq(vim.fn.readfile(path), { "external edit" })
	eq(vim.api.nvim_get_current_line(), "local  ")
end)
test("strip removes whitespace and saves", function()
	local path = edit("strip.txt", { "before  ", "tail\t" })
	config.buffer.strip()
	eq(vim.fn.readfile(path), { "before", "tail" })
end)
test("closing a modified unnamed draft preserves it", function()
	vim.cmd.enew({ bang = true })
	local buf = vim.api.nvim_get_current_buf()
	change({ "unsaved draft" })
	eq(config.buffer.unload(), false)
	assert(vim.api.nvim_buf_is_loaded(buf))
	eq(vim.api.nvim_get_current_line(), "unsaved draft")
end)
test("close all preserves buffers with external conflicts", function()
	local path, buf = edit("close-conflict.txt", { "original" })
	change({ "local" })
	vim.fn.writefile({ "external" }, path)
	vim.cmd.enew()
	config.buffer.unloadall()
	assert(vim.api.nvim_buf_is_loaded(buf))
	assert(vim.bo[buf].modified)
	eq(vim.fn.readfile(path), { "external" })
end)
test("unlisted buffers are not work buffers", function()
	local _, buf = edit("unlisted.txt", { "original" })
	vim.bo[buf].buflisted = false
	eq(config.buffer.work(buf), false)
end)
test("autosave still runs after an aborted exit", function()
	local path = edit("autosave.txt", { "original" })
	event("ExitPre")
	change({ "saved after aborted exit" })
	event("TextChanged")
	assert(vim.wait(2000, function()
		return not vim.bo.modified
	end, 50))
	eq(vim.fn.readfile(path), { "saved after aborted exit" })
end)
test("literal replacement handles punctuation and replacement escapes", function()
	edit("replace.txt", { "a.b/x a.b/x aXb/x" })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	vim.api.nvim_cmd({ cmd = "ReplaceWORD", bang = true, args = { "new/&~\\text" } }, {})
	eq(vim.api.nvim_get_current_line(), "new/&~\\text new/&~\\text aXb/x")
end)
test("path helpers handle missing paths and parents", function()
	local path = edit("paths.txt", { "text" })
	eq(config.path.exists(path), true)
	eq(config.path.exists(root .. "/absent"), false)
	eq(config.path.parentdir(), vim.fs.dirname(root))
end)
test("Git roots support worktree files and non-repository fallback", function()
	local project = root .. "/worktree"
	vim.fn.mkdir(project .. "/deep/source", "p")
	vim.fn.writefile({ "gitdir: /nonexistent/metadata" }, project .. "/.git")
	vim.cmd.edit(vim.fn.fnameescape(project .. "/deep/source/test.txt"))
	eq(config.git.root(), project)
	edit("nonrepo.txt", { "text" })
	eq(config.git.root(), root)
end)
test("Telescope resolves roots at invocation and locates snippets", function()
	local builtin = require("telescope.builtin")
	local original = builtin.find_files
	local captured
	builtin.find_files = function(opts)
		captured = opts
	end
	local ok, err = pcall(function()
		edit("search.txt", { "text" })
		telescope_find_files()
		eq(captured.cwd, root)
		telescope_find_snippets()
		eq(captured.cwd, vim.fs.joinpath(vim.fn.stdpath("config"), "format", "snipps"))
		eq(vim.fn.isdirectory(captured.cwd), 1)
	end)
	builtin.find_files = original
	assert(ok, err)
end)
test("opening C/C++ files creates no project configuration", function()
	edit("sample.cpp", { "int main() {return 0;}" })
	eq(vim.fn.filereadable(root .. "/.clang-format"), 0)
end)
test("clangd launch uses the project-root Release database when it exists", function()
	local build = vim.fs.joinpath(root, "build", "Release")
	local database = vim.fs.joinpath(build, "compile_commands.json")
	vim.fn.mkdir(build, "p")
	vim.fn.mkdir(root .. "/src", "p")
	vim.fn.writefile({ "gitdir: /nonexistent/metadata" }, root .. "/.git")
	vim.fn.writefile({ "[]" }, database)
	vim.cmd.edit(vim.fn.fnameescape(root .. "/src/code.cpp"))
	local clangd = vim.lsp.config.clangd
	local requested_root
	clangd.root_dir(0, function(path)
		requested_root = path
	end)
	eq(requested_root, vim.fs.normalize(root))
	local start = vim.lsp.rpc.start
	local argv, cwd
	vim.lsp.rpc.start = function(command, _, options)
		argv, cwd = command, options.cwd
		return {}
	end
	local ok, err = pcall(function()
		clangd.cmd({}, { root_dir = requested_root })
		eq(cwd, requested_root)
		eq(argv[2], "--background-index")
		eq(argv[3], "--compile-commands-dir=" .. build)
		vim.fn.delete(database)
		clangd.cmd({}, { root_dir = requested_root })
		eq(#argv, 2)
	end)
	vim.lsp.rpc.start = start
	assert(ok, err)
end)
test("file helpers preserve existing destinations and support spaces", function()
	local src, dest = root .. "/copy source", root .. "/copy destination"
	assert(config.file.write(src, "source\n"))
	assert(config.file.copy(src, dest))
	assert(config.file.write(src, "replacement\n"))
	assert(config.file.copy(src, dest))
	eq(vim.fn.readfile(dest), { "source" })
	assert(config.file.permissions(dest))
end)
test("Cwd and tree mappings support special paths", function()
	local previous = vim.fn.getcwd()
	local name = vim.fn.has("win32") == 1 and "directory with spaces & text" or "directory with spaces | text"
	local directory = vim.fs.joinpath(root, name)
	vim.fn.mkdir(directory, "p")
	local ok, err = pcall(function()
		vim.api.nvim_cmd({ cmd = "Cwd", args = { directory } }, {})
		eq(vim.fs.normalize(vim.fn.getcwd()), directory)
		assert(require("nvim-tree.api").tree.is_visible())
		require("nvim-tree.api").tree.close()
	end)
	vim.api.nvim_set_current_dir(previous)
	assert(ok, err)
end)
test("AI plugin loads and resolves local adapter configuration", function()
	require("lazy").load({ plugins = { "codecompanion.nvim" } })
	local cfg = require("codecompanion.config")
	eq(cfg.interactions.chat.adapter, "ollama")
	local adapter = require("codecompanion.adapters").resolve("ollama")
	eq(adapter.schema.model.default, "qwen2.5-coder:14b")
	local old_host = vim.env.OLLAMA_HOST
	vim.env.OLLAMA_HOST = "http://example.invalid:11434"
	local ok, err = pcall(function()
		local utils = require("codecompanion.adapters.utils")
		utils.get_env_vars(adapter)
		local url = utils.set_env_vars(adapter, adapter.url)
		eq(url, "http://127.0.0.1:11434/api/chat")
		eq(type(adapter.schema.model.choices), "table")
		local curl = require("plenary.curl")
		local job = require("plenary.job")
		local args = curl.post({ url = url, raw = adapter.raw, dry_run = true })
		local request = job:new({ command = "curl", args = args })
		eq(request.args[1], "--disable")
		eq(request.args[#request.args], url)
		assert(vim.tbl_contains(request.args, "--no-location"))
		assert(not vim.tbl_contains(request.args, "--nvim-local-ollama"))
		local outside = curl.post({ url = vim.env.OLLAMA_HOST, raw = adapter.raw, dry_run = true })
		assert(not pcall(job.new, job, { command = "curl", args = outside }))
	end)
	vim.env.OLLAMA_HOST = old_host
	assert(ok, err)
end)

vim.notify = original_notify
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
	if vim.api.nvim_buf_is_loaded(buf) then
		vim.bo[buf].modified = false
	end
end
vim.fn.delete(root, "rf")
print(string.format("%d passed, %d failed", passed, #failures))
if #failures > 0 then
	vim.cmd("cquit 1")
else
	vim.cmd("qa!")
end

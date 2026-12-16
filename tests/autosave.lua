local root = vim.fn.getcwd()
local fixture = vim.fn.tempname()
vim.fn.mkdir(fixture, "p")
local child = vim.fn.jobstart({
	vim.v.progpath,
	"--embed",
	"--headless",
	"-u",
	"NONE",
	"-i",
	"NONE",
	"-n",
}, { rpc = true })
assert(child > 0, "Could not start the isolated Neovim instance")

local function lua(code, ...)
	return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
end

local function eq(actual, expected)
	assert(vim.deep_equal(actual, expected), "expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual))
end

local function wait_for(predicate)
	assert(vim.wait(2000, predicate, 20), "Timed out waiting for the expected state")
end

local function input(keys, lines)
	local encoded = vim.api.nvim_replace_termcodes(keys, true, false, true)
	eq(vim.rpcrequest(child, "nvim_input", encoded), #encoded)
	if lines then
		wait_for(function()
			return vim.deep_equal(vim.rpcrequest(child, "nvim_buf_get_lines", 0, 0, -1, false), lines)
		end)
	end
end

local function open(name, lines)
	local path = vim.fs.joinpath(fixture, name .. ".txt")
	eq(vim.fn.writefile(lines, path), 0)
	lua(
		[[
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if vim.api.nvim_buf_is_loaded(buf) then
				vim.bo[buf].modified = false
			end
		end
		vim.cmd.edit(vim.fn.fnameescape(...))
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
	]],
		path
	)
	eq(vim.rpcrequest(child, "nvim_buf_get_lines", 0, 0, -1, false), lines)
	eq(lua("return (config.buffer.disk_changed())"), false)
	return path
end

local failures, passed = {}, 0
local function test(name, fn)
	input("<Esc>")
	wait_for(function()
		return vim.rpcrequest(child, "nvim_get_mode").mode == "n"
	end)
	lua("_G.autosave_errors = {}; _G.autosave_notifications = {}")
	local ok, err = xpcall(function()
		fn()
		eq(lua("return autosave_errors"), {})
	end, debug.traceback)
	if ok then
		passed = passed + 1
		print("PASS " .. name)
	else
		table.insert(failures, name)
		print("FAIL " .. name .. ": " .. tostring(err))
		print(vim.inspect(lua([[
			return {
				notifications = autosave_notifications,
				disk = { config.buffer.disk_changed() },
				messages = vim.fn.execute("messages"),
			}
		]])))
	end
end

local ok, err = xpcall(function()
	lua(
		[[
		vim.opt.runtimepath:prepend(...)
		vim.o.hidden = true
		vim.o.swapfile = false
		vim.o.backup = false
		vim.o.writebackup = false
		vim.o.undofile = false
		_G.autosave_errors = {}
		_G.autosave_notifications = {}
		vim.notify = function(message, level)
			table.insert(autosave_notifications, tostring(message))
			if level == vim.log.levels.ERROR then
				table.insert(autosave_errors, tostring(message))
			end
		end
		_G.config = {}
		require("functions.str")
		require("functions.buffer")
		require("custom.auto")
	]],
		root
	)
	vim.rpcrequest(child, "nvim_ui_attach", 80, 24, { rgb = true })

	test("normal-mode navigation saves edits without waiting for idle", function()
		local path = open("navigation", { "alpha", "beta", "gamma" })
		input("rA", { "Alpha", "beta", "gamma" })
		-- Moving faster than the debounce interval must not postpone saving.
		for _ = 1, 6 do
			input("j")
			vim.wait(100)
			input("k")
			vim.wait(100)
		end
		eq(vim.fn.readfile(path), { "Alpha", "beta", "gamma" })
		assert(not lua("return vim.bo.modified"))
	end)

	test("stationary normal-mode edits save after a pause", function()
		local path = open("stationary", { "alpha", "beta" })
		input("rA", { "Alpha", "beta" })
		wait_for(function()
			return vim.deep_equal(vim.fn.readfile(path), { "Alpha", "beta" })
		end)
	end)

	test("normal-mode delete, put, undo and redo are saved", function()
		local path = open("normal-commands", { "alpha", "beta", "gamma" })
		for _, step in ipairs({
			{ "dd", { "beta", "gamma" } },
			{ "p", { "beta", "alpha", "gamma" } },
			{ "u", { "beta", "gamma" } },
			{ "<C-r>", { "beta", "alpha", "gamma" } },
		}) do
			input(step[1], step[2])
			wait_for(function()
				return vim.deep_equal(vim.fn.readfile(path), step[2])
			end)
		end
	end)

	test("insert-mode pauses still save edits", function()
		local path = open("insert", { "alpha", "beta" })
		input("iX", { "Xalpha", "beta" })
		wait_for(function()
			return vim.deep_equal(vim.fn.readfile(path), { "Xalpha", "beta" })
		end)
		input("<Esc>")
	end)

	test("navigation does not rewrite an unchanged buffer", function()
		local path = open("unchanged", { "alpha", "beta" })
		local before = assert(vim.uv.fs_stat(path))
		input("jk")
		vim.wait(1000)
		local after = assert(vim.uv.fs_stat(path))
		eq(after.mtime, before.mtime)
		eq(vim.fn.readfile(path), { "alpha", "beta" })
	end)

	test("navigation preserves readonly drafts", function()
		local path = open("readonly", { "alpha", "beta" })
		lua("vim.bo.readonly = true")
		input("rA", { "Alpha", "beta" })
		input("j")
		vim.wait(1000)
		eq(vim.fn.readfile(path), { "alpha", "beta" })
		assert(lua("return vim.bo.modified"))
		lua("vim.bo.readonly = false")
	end)

	test("navigation cannot overwrite external changes", function()
		local path = open("conflict", { "alpha", "beta" })
		lua(
			[[
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Alpha", "beta" })
			assert(vim.fn.writefile({ "external edit" }, ...) == 0)
		]],
			path
		)
		input("j")
		vim.wait(1000)
		eq(vim.fn.readfile(path), { "external edit" })
		eq(vim.rpcrequest(child, "nvim_buf_get_lines", 0, 0, -1, false), { "Alpha", "beta" })
		assert(lua("return vim.bo.modified"))
	end)

	test("navigation cannot overwrite same-size changes with preserved timestamps", function()
		local path = open("same-stamp", { "alpha", "beta" })
		assert(vim.uv.fs_utime(path, 1000000000, 1000000000))
		assert(lua("return config.buffer.refresh_if_content_unchanged()"))
		local before = assert(vim.uv.fs_stat(path))
		lua(
			[[
			local path = ...
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Alpha", "beta" })
			assert(vim.fn.writefile({ "other", "text" }, path) == 0)
			assert(vim.uv.fs_utime(path, 1000000000, 1000000000))
		]],
			path
		)
		local after = assert(vim.uv.fs_stat(path))
		eq({ after.size, after.mtime }, { before.size, before.mtime })
		input("j")
		vim.wait(1000)
		eq(vim.fn.readfile(path), { "other", "text" })
		assert(lua("return vim.bo.modified"))
	end)

	test("navigation cannot recreate an externally deleted file", function()
		local path = open("deleted", { "alpha", "beta" })
		lua(
			[[
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Alpha", "beta" })
			assert(vim.fn.delete(...) == 0)
		]],
			path
		)
		input("j")
		vim.wait(1000)
		eq(vim.fn.filereadable(path), 0)
		assert(lua("return vim.bo.modified"))
	end)

	test("navigation detects replacement even when file contents are unchanged", function()
		local path = open("replaced", { "alpha", "beta" })
		local replacement = vim.fs.joinpath(fixture, "replacement.txt")
		eq(vim.fn.writefile({ "alpha", "beta" }, replacement), 0)
		lua(
			[[
			local replacement, path = ...
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Alpha", "beta" })
			assert(vim.uv.fs_rename(replacement, path))
		]],
			replacement,
			path
		)
		input("j")
		vim.wait(1000)
		eq(vim.fn.readfile(path), { "alpha", "beta" })
		assert(lua("return vim.bo.modified"))
	end)
end, debug.traceback)

vim.rpcnotify(child, "nvim_command", "set nomodified | qall!")
local status = vim.fn.jobwait({ child }, 2000)[1]
if status == -1 then
	vim.fn.jobstop(child)
	status = vim.fn.jobwait({ child }, 2000)[1]
end
vim.fn.delete(fixture, "rf")
assert(ok, err)
assert(status == 0, "Isolated Neovim did not exit cleanly: " .. status)
print(string.format("%d passed, %d failed", passed, #failures))
if #failures > 0 then
	vim.cmd("cquit 1")
end

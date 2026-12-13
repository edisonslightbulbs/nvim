local uv = vim.uv
local suites = { check = true, integration = true }
local suite, profile = arg[1], arg[2]
if not suites[suite] or not profile then
	print("Usage: nvim --headless -u NONE -l tests/run.lua check|integration PROFILE")
	vim.cmd("cquit 2")
end

local data_home = vim.fn.fnamemodify(vim.fs.joinpath(profile, "data"), ":p")
local data_name = vim.fn.has("win32") == 1 and "nvim-data" or "nvim"
local data = uv.fs_realpath(vim.fs.joinpath(data_home, data_name))
local live_data = uv.fs_realpath(vim.fn.stdpath("data"))
if not data or data == live_data then
	print("PROFILE must provide its own provisioned data/" .. data_name .. " directory")
	vim.cmd("cquit 2")
end

local workspace = vim.fn.getcwd()
local listed = vim.system({
	"git",
	"ls-files",
	"-z",
	"--cached",
	"--others",
	"--exclude-standard",
}, { cwd = workspace }):wait()
if listed.code ~= 0 then
	print(listed.stderr)
	vim.cmd("cquit 2")
end

local fixture, err = uv.fs_mkdtemp(vim.fn.tempname() .. "-XXXXXX")
if not fixture then
	print(err)
	vim.cmd("cquit 2")
end

local exit_code = 2
local ok, failure = xpcall(function()
	local config = vim.fs.joinpath(fixture, "config", "nvim")
	for path in vim.gsplit(listed.stdout, "\0", { plain = true, trimempty = true }) do
		local origin = vim.fs.joinpath(workspace, path)
		local stat = uv.fs_lstat(origin)
		if stat then
			assert(stat.type == "file", "Unsupported fixture path: " .. path)
			local target = vim.fs.joinpath(config, path)
			vim.fn.mkdir(vim.fs.dirname(target), "p")
			assert(uv.fs_copyfile(origin, target, { excl = true }))
		end
	end

	-- Set the profile before init.lua loads Lazy, Mason or any tool consumers.
	local result = vim.system({
		vim.v.progpath,
		"--headless",
		"-u",
		vim.fs.joinpath(config, "init.lua"),
		"-i",
		"NONE",
		"+lua vim.schedule(function() local ok, err = xpcall(function() dofile('tests/"
			.. suite
			.. ".lua') end, debug.traceback); if not ok then vim.api.nvim_err_writeln(err); vim.cmd('cquit') end end)",
	}, {
		cwd = config,
		env = {
			NVIM_APPNAME = "nvim",
			XDG_CONFIG_HOME = vim.fs.joinpath(fixture, "config"),
			XDG_DATA_HOME = data_home,
			XDG_STATE_HOME = vim.fs.joinpath(fixture, "state"),
			XDG_CACHE_HOME = vim.fs.joinpath(fixture, "cache"),
			XDG_CONFIG_DIRS = vim.fs.joinpath(fixture, "config-system"),
			XDG_DATA_DIRS = vim.fs.joinpath(fixture, "data-system"),
			NEOVIM_NO_PROVISION = "1",
		},
		text = true,
		timeout = 300000,
	}):wait()
	if result.stdout and result.stdout ~= "" then
		print(result.stdout)
	end
	if result.stderr and result.stderr ~= "" then
		print(result.stderr)
	end
	exit_code = result.code == 0 and result.signal == 0 and 0 or 1
end, debug.traceback)
vim.fn.delete(fixture, "rf")
if not ok then
	print(failure)
end
if exit_code ~= 0 then
	vim.cmd("cquit " .. exit_code)
end

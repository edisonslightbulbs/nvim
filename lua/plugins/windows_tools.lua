local M = {}
local uv = vim.uv

local tools = {
	{
		name = "w64devkit-2.12.1",
		url = "https://github.com/skeeto/w64devkit/releases/download/v2.12.1/w64devkit-x64-2.12.1.7z.exe",
		sha256 = "4b83a2d99084cd47a63d7845cfcf6cb21423a2b941ef59f7b17d152d82e3333a",
		kind = "sfx",
		folder = "w64devkit",
		bin = "bin",
		executables = { "gcc.exe", "make.exe", "sh.exe" },
	},
	{
		name = "node-v24.24.0",
		url = "https://nodejs.org/download/release/v24.24.0/node-v24.24.0-win-x64.zip",
		sha256 = "97cde0e6f2bfc44422cdb37ea507ca06f257b8bd70852ee532d44684e46561fc",
		kind = "zip",
		folder = "node-v24.24.0-win-x64",
		executables = { "node.exe", "npm.cmd" },
	},
	{
		name = "ripgrep-16.0.0",
		url = "https://github.com/BurntSushi/ripgrep/releases/download/16.0.0/ripgrep-16.0.0-x86_64-pc-windows-msvc.zip",
		sha256 = "f418ae83e63046a94a7b5f3a44bf3a169f66e689164856ecee02547131c73931",
		kind = "zip",
		folder = "ripgrep-16.0.0-x86_64-pc-windows-msvc",
		executables = { "rg.exe" },
	},
	{
		name = "jq-1.8.2",
		url = "https://github.com/jqlang/jq/releases/download/jq-1.8.2/jq-windows-amd64.exe",
		sha256 = "a6fc67fedaf9128a3309a1e2ebb8b986aeccf70122ee46d2cb4849e423f0c627",
		kind = "exe",
		executables = { "jq.exe" },
	},
}

local function directory(path)
	local entry, err, code = uv.fs_lstat(path)
	assert(not entry or entry.type == "directory", "Inspect the preserved Windows tool path: " .. path)
	assert(entry or code == "ENOENT", tostring(err))
	return entry ~= nil
end

local function bin_dir(path, tool)
	return tool.bin and vim.fs.joinpath(path, tool.bin) or path
end

local function ready(path, tool)
	return directory(path)
		and directory(bin_dir(path, tool))
		and vim.iter(tool.executables):all(function(exe)
			local entry = uv.fs_lstat(vim.fs.joinpath(bin_dir(path, tool), exe))
			return entry and entry.type == "file"
		end)
end

local function system_tool(name)
	local path = vim.fs.joinpath(assert(vim.env.SystemRoot, "Missing Windows SystemRoot"), "System32", name)
	assert(vim.fn.executable(path) == 1, "Windows bootstrap requires " .. path)
	return path
end

local function promote(source, destination)
	-- Scanners can briefly hold newly extracted executables open.
	for attempt = 1, 50 do
		assert(not directory(destination), "Windows install path appeared during installation: " .. destination)
		local moved, err, code = uv.fs_rename(source, destination)
		if moved then
			return
		end
		if attempt == 50 or (code ~= "EPERM" and code ~= "EACCES" and code ~= "EBUSY") then
			error(("Cannot promote %s to %s: %s"):format(source, destination, err or code))
		end
		uv.sleep(100)
	end
end

function M.setup_mason()
	local root = vim.fs.normalize(require("mason.settings").current.install_root_dir):lower()
	local fs = require("mason-core.fs").sync
	local rename = fs.rename
	-- The pinned Mason discards uv's rename error before linking the package.
	fs.rename = function(source, destination)
		local from, to = vim.fs.normalize(source):lower(), vim.fs.normalize(destination):lower()
		if
			vim.fs.dirname(from) == vim.fs.joinpath(root, "staging")
			and vim.fs.dirname(to) == vim.fs.joinpath(root, "packages")
			and vim.fs.basename(from) == vim.fs.basename(to)
		then
			return promote(source, destination)
		end
		return rename(source, destination)
	end
end

local function install(root, destination, tool, run)
	assert(not directory(destination), "Inspect the incomplete Windows tool installation: " .. destination)
	vim.fn.mkdir(root, "p")
	local stage = assert(uv.fs_mkdtemp(vim.fs.joinpath(root, "stage-XXXXXX")))
	local payload = vim.fs.joinpath(stage, "payload")
	local artifact = vim.fs.joinpath(stage, tool.kind == "zip" and "asset.zip" or "asset.exe")
	assert(uv.fs_mkdir(payload, 448))

	vim.notify("Preparing Windows tool: " .. tool.name)
	run(stage, {
		system_tool("curl.exe"),
		"--disable",
		"--fail",
		"--silent",
		"--show-error",
		"--location",
		"--proto",
		"=https",
		"--proto-redir",
		"=https",
		"--connect-timeout",
		"15",
		"--retry",
		"2",
		"--retry-all-errors",
		"--retry-max-time",
		"100",
		"--max-time",
		"110",
		"--output",
		artifact,
		tool.url,
	})
	local certificate = run(stage, { system_tool("certutil.exe"), "-hashfile", artifact, "SHA256" })
	local hash = vim.iter(vim.split(certificate, "\n", { plain = true }))
		:map(function(line)
			return (line:gsub("%s", ""):lower())
		end)
		:find(function(line)
			return #line == 64 and line:match("^%x+$")
		end)
	assert(hash == tool.sha256, "Checksum mismatch; inspect the preserved download: " .. artifact)

	if tool.kind == "sfx" then
		run(stage, { artifact, "-y", "-opayload" })
	elseif tool.kind == "zip" then
		run(stage, { system_tool("tar.exe"), "-xf", artifact, "-C", payload })
	else
		assert(uv.fs_rename(artifact, vim.fs.joinpath(payload, tool.executables[1])))
	end

	local source = tool.folder and vim.fs.joinpath(payload, tool.folder) or payload
	assert(ready(source, tool), "Windows tool archive did not produce its expected files: " .. stage)
	promote(source, destination)
	if tool.kind ~= "exe" then
		assert(uv.fs_unlink(artifact))
	end
	if tool.folder then
		assert(uv.fs_rmdir(payload))
	end
	assert(uv.fs_rmdir(stage))
end

function M.setup(run, offline)
	local root = vim.fs.joinpath(vim.fn.stdpath("data"), "windows-tools")
	directory(root)
	for _, tool in ipairs(tools) do
		if not vim.iter(tool.executables):all(function(exe)
			return vim.fn.exepath(exe) ~= ""
		end) then
			local destination = vim.fs.joinpath(root, tool.name)
			local available = ready(destination, tool)
			assert(available or not offline, "Missing " .. tool.name .. " in the provisioned Windows profile")
			if not available and run then
				assert(
					vim.uv.os_uname().machine == "x86_64",
					"Install " .. tool.name .. " for this Windows architecture on PATH"
				)
				install(root, destination, tool, run)
				available = true
			end
			if available then
				local bin = bin_dir(destination, tool)
				if tool.bin then
					-- Keep the compiler bundle's Unix utilities behind native Windows tools.
					vim.env.PATH = vim.env.PATH .. ";" .. bin
				else
					vim.env.PATH = bin .. ";" .. vim.env.PATH
				end
			end
		end
	end
end

function M.install_uv(root, run)
	local arch = ({ x64 = "x86_64", x86 = "i686", arm64 = "aarch64" })[jit.arch]
	local hashes = {
		x86_64 = "edd61f7f5728a56cc62455386661860bdfc7bab65872f39b0c25bdcc1d8e1beb",
		i686 = "eb4bd7285a512ebc4122f65a21b72e3f7072610d62164f43ca6aca280c39f6fd",
		aarch64 = "72eed595983a4d7d22d79f21065b0f4479cc7e5c7a89104bb410c8f47559a878",
	}
	assert(arch, "No native uv bootstrap asset for " .. jit.arch)
	install(root, vim.fs.joinpath(root, "uv-bin"), {
		name = "uv-0.13.9",
		url = "https://github.com/astral-sh/uv/releases/download/0.13.9/uv-" .. arch .. "-pc-windows-msvc.zip",
		sha256 = hashes[arch],
		kind = "zip",
		executables = { "uv.exe" },
	}, run)
end

return M

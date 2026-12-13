local M = {}

local function package_file(directory, relative)
	if type(relative) ~= "string" then
		return nil
	end
	local path = vim.uv.fs_realpath(vim.fs.joinpath(directory, relative))
	if path then
		local normalized = vim.fs.normalize(path):lower()
		local prefix = vim.fs.normalize(directory):lower() .. "/"
		if vim.startswith(normalized, prefix) then
			return path
		end
	end
end

local function read_json(path)
	local ok, value = pcall(function()
		return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
	end)
	return ok and type(value) == "table" and value or nil
end

-- Mason creates .cmd launchers for all Windows packages. Use the receipt's
-- actual binary, or the named npm package's entry point with native Node.
function M.windows(package_name, command, npm_name, env)
	local root = require("mason.settings").current.install_root_dir
	local directory = vim.uv.fs_realpath(vim.fs.joinpath(root, "packages", package_name))
	local err = ("%s: missing native Mason entry point; repair %s in :Mason"):format(command, package_name)

	if not directory then
		local native = not npm_name and vim.fn.exepath(command .. ".exe")
		if native and native ~= "" then
			return { native }
		end
		return nil, err
	end
	if npm_name then
		local prefix = "node_modules/" .. npm_name
		local manifest = package_file(directory, prefix .. "/package.json")
		local package = manifest and read_json(manifest)
		local bin = package and type(package.bin) == "table" and package.bin[command]
		local entry = type(bin) == "string" and package_file(directory, vim.fs.joinpath(prefix, bin))
		if not entry or vim.fn.filereadable(entry) ~= 1 then
			return nil, err
		end
		local node = vim.fn.exepath("node.exe")
		if node == "" or vim.fn.executable(node) ~= 1 then
			return nil, command .. ": native Windows Node.js is unavailable"
		end
		local ok, result = pcall(function()
			return vim.system({ node, "-p", "process.platform" }, { env = env, text = true }):wait(10000)
		end)
		if not ok or result.code ~= 0 or (result.stdout or ""):gsub("%s+$", "") ~= "win32" then
			return nil, command .. ": Node.js failed its native Windows runtime check"
		end
		return { node, entry }
	end

	local receipt_path = package_file(directory, "mason-receipt.json")
	local receipt = receipt_path and read_json(receipt_path)
	local links = receipt and receipt.name == package_name and vim.tbl_get(receipt, "links", "bin")
	local target = type(links) == "table" and package_file(directory, links[command .. ".cmd"] or links[command])
	if not target or target:lower():sub(-4) ~= ".exe" or vim.fn.executable(target) ~= 1 then
		return nil, err
	end
	return { target }
end

return M

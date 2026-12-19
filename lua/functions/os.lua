local M = {}

-- returns delimeter separated tokens
config.os = function()
	local uname_info = vim.loop.os_uname()
	local sysname = uname_info.sysname

	if sysname == "Linux" then
		return "Linux"
	elseif sysname == "Darwin" then
		return "macOS"
	elseif sysname == "Windows_NT" then
		return "Windows"
	else
		return "Unknown"
	end
end

function M.native_executable(path)
	if type(path) ~= "string" or path == "" or vim.fn.executable(path) ~= 1 then
		return false
	end
	if not path:match("^/") and not path:match("^%a:[/\\]") and not path:match("^\\\\") then
		return false
	end
	local fs = vim.uv or vim.loop
	local descriptor = fs.fs_open(path, "r", 0)
	if not descriptor then
		return false
	end
	local header = fs.fs_read(descriptor, 4, 0)
	fs.fs_close(descriptor)
	if vim.fn.has("win32") == 1 then
		return type(header) == "string" and header:sub(1, 2) == "MZ"
	end
	if vim.fn.has("macunix") == 1 then
		return header == "\207\250\237\254"
			or header == "\254\237\250\207"
			or header == "\202\254\186\190"
			or header == "\190\186\254\202"
	end
	return header == "\127ELF"
end

return M

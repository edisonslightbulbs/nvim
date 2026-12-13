_G.config.file = {}
local uv = vim.uv or vim.loop

local function report(message)
	vim.notify(message, vim.log.levels.ERROR)
end

config.file.exists = function(path)
	return uv.fs_stat(path) ~= nil
end

config.file.read = function(path, callback)
	local file, err = io.open(path, "rb")
	if not file then
		report("Failed to open source file: " .. tostring(err))
		return
	end
	local data = file:read("*a")
	file:close()
	if data then
		callback(data)
	end
end

config.file.permissions = function(path)
	local ok, err = uv.fs_chmod(path, 420) -- 0644; no shell or platform-specific command.
	if not ok then
		report("Failed to set permissions: " .. tostring(err))
	end
	return ok
end

config.file.write = function(path, data)
	local file, err = io.open(path, "wb")
	if not file then
		report("Failed to open destination file: " .. tostring(err))
		return false
	end
	local ok, write_error = file:write(data)
	file:close()
	if not ok then
		report("Failed to write destination file: " .. tostring(write_error))
		return false
	end
	return true
end

config.file.copy = function(source, destination)
	if config.file.exists(destination) then
		return true
	end
	-- Exclusive copy also protects against another process creating the target.
	local ok, err = uv.fs_copyfile(source, destination, { excl = true })
	if not ok then
		report("Failed to copy file: " .. tostring(err))
	end
	return ok
end

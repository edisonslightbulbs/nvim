-- table for path functions and variables
_G.config.path = {}

-- cross platform seperator
config.path.sep = package.config:sub(1, 1)
config.path.snippets = vim.fs.joinpath(vim.fn.stdpath("config"), "format", "snipps")

-- join path
config.path.join = function(...)
	return table.concat({ ... }, config.path.sep)
end

-- check if path exists
config.path.exists = function(path)
	return (vim.uv or vim.loop).fs_stat(path) ~= nil
end

-- get current work directory
config.path.cwd = function()
	local path = vim.api.nvim_buf_get_name(0)
	return path ~= "" and vim.fs.dirname(path) or vim.fn.getcwd()
end

-- get parent directory
config.path.parentdir = function()
	return vim.fs.dirname(config.path.cwd())
end

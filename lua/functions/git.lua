_G.config.git = {}

-- vim.fs.root also recognizes the .git file used by Git worktrees.
config.git.root = function(bufid)
	local filename = vim.api.nvim_buf_get_name(bufid or 0)
	local directory = filename ~= "" and vim.fs.dirname(filename) or vim.fn.getcwd()
	return vim.fs.root(directory, ".git") or directory
end

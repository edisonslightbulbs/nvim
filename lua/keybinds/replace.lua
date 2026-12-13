local function replace(opts, expansion)
	local word = vim.fn.expand(expansion)
	if word == "" then
		return
	end
	-- Both the search and replacement are literal, including /, &, and \.
	local pattern = "\\V" .. vim.fn.escape(word, "\\/")
	local replacement = vim.fn.escape(opts.args, "\\/&~")
	local view = vim.fn.winsaveview()
	local ok, err = pcall(vim.cmd, "%s/" .. pattern .. "/" .. replacement .. "/g" .. (opts.bang and "" or "c"))
	vim.fn.winrestview(view)
	if not ok then
		vim.notify(tostring(err), vim.log.levels.ERROR)
	end
end

vim.api.nvim_create_user_command("ReplaceWord", function(opts)
	replace(opts, "<cword>")
end, { nargs = 1, bang = true, desc = "Replace literal word (! skips confirmation)" })

vim.api.nvim_create_user_command("ReplaceWORD", function(opts)
	replace(opts, "<cWORD>")
end, { nargs = 1, bang = true, desc = "Replace literal WORD (! skips confirmation)" })

vim.keymap.set("n", "<leader>r", ":ReplaceWord ")
vim.keymap.set("n", "<leader>R", ":ReplaceWORD ")

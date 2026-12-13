local M = {}
local uv = vim.uv

local function compile(source)
	local words = vim.fn.readfile(source)
	local identity = vim.fn.sha256(table.concat(words, "\n"))
	local runtime = vim.fs.joinpath(vim.fn.stdpath("state"), "curated-spell", identity)
	local directory = vim.fs.joinpath(runtime, "spell")
	local names = { "en.utf-8.add.spl", "de.utf-8.add.spl" }
	if vim.iter(names):all(function(name)
		return vim.fn.filereadable(vim.fs.joinpath(directory, name)) == 1
	end) then
		return runtime
	end

	vim.fn.mkdir(directory, "p", 448)
	local temporary, err = uv.fs_mkdtemp(vim.fs.joinpath(directory, "compile-XXXXXX"))
	if not temporary then
		error(err)
	end
	local input = vim.fs.joinpath(temporary, "en.utf-8.add")
	local ok, failure = pcall(function()
		assert(vim.fn.writefile(words, input) == 0, "could not copy the curated words")
		vim.cmd("silent mkspell " .. vim.fn.fnameescape(input))
		for _, name in ipairs(names) do
			local compiled = vim.fs.joinpath(directory, name)
			if vim.fn.filereadable(compiled) ~= 1 then
				local staged = vim.fs.joinpath(temporary, "ready-" .. name)
				assert(uv.fs_copyfile(input .. ".spl", staged, { excl = true }))
				local moved, move_error = uv.fs_rename(staged, compiled)
				if not moved and vim.fn.filereadable(compiled) ~= 1 then
					error(move_error)
				end
			end
		end
	end)
	vim.fn.delete(temporary, "rf")
	if not ok then
		error(failure)
	end
	return runtime
end

function M.setup()
	local state = vim.fn.stdpath("state")
	local directory = vim.fs.joinpath(state, "spell")
	vim.fn.mkdir(directory, "p", 448)
	-- Only this per-profile list is writable through zg, zw and counted variants.
	vim.opt.spellfile = { vim.fs.joinpath(directory, "local.utf-8.add") }

	local source = vim.fs.joinpath(vim.fn.stdpath("config"), "spell", "spellings.utf-8.add")
	local ok, runtime = pcall(compile, source)
	if ok then
		M.runtime = runtime
		vim.opt.runtimepath:append(runtime)
	else
		vim.notify("Could not load the curated spelling list: " .. tostring(runtime), vim.log.levels.WARN)
	end

	vim.opt.spelllang = { "en_us", "de_de" }
	vim.opt.spellcapcheck = ""
	vim.opt.spell = true
end

return M

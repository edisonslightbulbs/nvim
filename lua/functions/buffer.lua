-- table for buffer functions and variables
_G.config.buffer = {}

local disk_state, pending_reads, pending_writes = {}, {}, {}
local disk_conflict_notified, guarded_writes = {}, {}

local uv = vim.uv or vim.loop
local max_tracked_file_size = 1024 * 1024
local read_flags = (uv.constants.O_RDONLY or 0) + (uv.constants.O_NONBLOCK or 0)

local function current_buf(bufid)
	return (bufid == nil or bufid == 0) and vim.api.nvim_get_current_buf() or bufid
end

local function time_key(time)
	return time and (time.sec .. ":" .. time.nsec) or ""
end

local function file_state_key(stat, omit_device)
	return table.concat({
		stat.type,
		omit_device and "" or stat.dev,
		stat.ino,
		stat.size,
		stat.mode,
		time_key(stat.mtime),
		time_key(stat.ctime),
	}, ":")
end

local function snapshot(path, stat)
	if not stat then
		return { path = path }
	end

	local state = {
		path = path,
		stamp = file_state_key(stat),
		mtime = time_key(stat.mtime),
		dev = stat.dev,
		ino = stat.ino,
	}

	-- Explicit writes to larger files get the metadata check without caching
	-- their contents. Automatic writes still enforce the size limit.
	if stat.size > max_tracked_file_size then
		return state
	end

	local fd = uv.fs_open(path, read_flags, 0)
	if not fd then
		return nil
	end
	local before = uv.fs_fstat(fd)
	-- Windows stat and fstat can report different volume-ID formats. Compare
	-- devices within each API, not between path and handle metadata.
	local omit_device = vim.fn.has("win32") == 1
	if before and file_state_key(before, omit_device) == file_state_key(stat, omit_device) then
		state.content = stat.size == 0 and "" or uv.fs_read(fd, stat.size, 0)
	end
	local after = uv.fs_fstat(fd)
	uv.fs_close(fd)

	local current = uv.fs_stat(path)
	if
		state.content == nil
		or #state.content ~= stat.size
		or not after
		or file_state_key(after) ~= file_state_key(before)
		or not current
		or file_state_key(current) ~= state.stamp
	then
		return nil
	end
	return state
end

local function same_snapshot(a, b)
	return a and b and a.path == b.path and a.stamp == b.stamp and a.content == b.content
end

local function commit(bufid, state)
	if state then
		state.native_mtime = state.mtime
		disk_state[bufid] = state
		disk_conflict_notified[bufid] = nil
	end
end

local function display_path(path)
	if config.str.empty(path) then
		return "[unnamed buffer]"
	end

	return vim.fn.fnamemodify(path, ":~:.")
end

local function event_target(args)
	local filename = vim.api.nvim_buf_get_name(args.buf)
	if filename == "" or args.file == "" then
		return false
	end
	local event_path = vim.fn.fnamemodify(args.file, ":p")
	local current_path = filename
	if vim.fn.has("win32") == 1 then
		event_path = event_path:gsub("\\", "/"):lower()
		current_path = current_path:gsub("\\", "/"):lower()
	end
	return event_path == current_path
end

local function observe(bufid)
	local ok, filename, stat = config.buffer.file_target(bufid)
	if ok then
		return snapshot(filename, stat)
	end
end

-- returns buffer count including no name buffer
config.buffer.count = function()
	return vim.fn.len(vim.fn.getbufinfo({ buflisted = true }))
end

-- returns true or false on last buffer check
config.buffer.last = function()
	if config.buffer.count() <= 1 then
		return true
	end
	return false
end

-- returns true or false on noname buffer check
config.buffer.noname = function()
	if
		vim.bo.modifiable
		and config.str.empty(vim.bo.buftype)
		and config.str.empty(vim.fn.expand("%"))
		and config.str.empty(vim.bo.filetype)
	then
		return true
	end
	return false
end

config.buffer.file_target = function(bufid)
	bufid = current_buf(bufid)
	local filename = vim.api.nvim_buf_get_name(bufid)
	if filename == "" or vim.bo[bufid].buftype ~= "" then
		return false, filename, nil, "not a regular buffer"
	end

	local stat, _, code = uv.fs_stat(filename)
	if stat then
		return stat.type == "file", filename, stat, "not a regular file"
	end

	if code == "ENOENT" then
		-- A dangling link is an occupied target rather than a new filename.
		local link, _, link_code = uv.fs_lstat(filename)
		if not link and link_code == "ENOENT" then
			return true, filename
		end
	end
	return false, filename, nil, "cannot check the file target"
end

config.buffer.begin_disk_read = function(args)
	local bufid = args.buf
	pending_reads[bufid] = nil
	if event_target(args) then
		disk_state[bufid] = nil
		pending_reads[bufid] = observe(bufid)
	end
end

config.buffer.finish_disk_read = function(args)
	local before = pending_reads[args.buf]
	pending_reads[args.buf] = nil
	-- Neovim marks incomplete or failed native reads readonly.
	if before and before.stamp and not vim.bo[args.buf].readonly and event_target(args) then
		local after = observe(args.buf)
		if same_snapshot(before, after) then
			commit(args.buf, after)
		end
	end
end

config.buffer.track_new_target = function(args)
	local bufid = args.buf
	local ok, filename, stat = config.buffer.file_target(bufid)
	local previous = disk_state[bufid]
	pending_reads[bufid] = nil
	if args.event == "BufNewFile" or (previous and previous.path ~= filename) then
		disk_state[bufid] = nil
		disk_conflict_notified[bufid] = nil
		previous = nil
	end
	if not previous then
		-- Opening or renaming a new buffer only establishes known absence.
		if ok and not stat then
			commit(bufid, { path = filename })
		end
	end
end

config.buffer.clear_disk_state = function(bufid)
	bufid = current_buf(bufid)
	disk_state[bufid], pending_reads[bufid], pending_writes[bufid] = nil, nil, nil
	disk_conflict_notified[bufid] = nil
end

local function save_number(bufid)
	-- Neovim increments this after a successful whole-buffer native write.
	return vim.fn.undotree(bufid).save_last
end

local function record_native_write(bufid)
	local state = observe(bufid)
	if state and state.stamp then
		commit(bufid, state)
	else
		disk_state[bufid] = nil
	end
end

config.buffer.begin_disk_write = function(args)
	local bufid = args.buf
	pending_writes[bufid] = event_target(args) and save_number(bufid) or nil
end

config.buffer.finish_disk_write = function(args)
	local bufid = args.buf
	local before = pending_writes[bufid]
	pending_writes[bufid] = nil
	if before == nil or not event_target(args) then
		return
	end
	local guarded = guarded_writes[bufid]
	if guarded then
		guarded.post_seen = true
	end
	if save_number(bufid) > before then
		record_native_write(bufid)
	end
end

local function current_state(bufid)
	local ok, filename, stat, reason = config.buffer.file_target(bufid)
	if not ok then
		return nil, filename, reason
	end

	local previous = disk_state[bufid]
	if not previous or previous.path ~= filename then
		return nil, filename, "no verified disk baseline"
	end
	if not stat then
		if previous.stamp then
			return nil, filename, "deleted outside Neovim"
		end
		return previous, filename
	end
	if not previous.stamp then
		return nil, filename, "created outside Neovim"
	end
	if stat.dev ~= previous.dev or stat.ino ~= previous.ino then
		return nil, filename, "replaced outside Neovim"
	end

	local state = snapshot(filename, stat)
	if not state then
		return nil, filename, "cannot verify disk contents"
	end
	if not same_snapshot(previous, state) and (state.content == nil or state.content ~= previous.content) then
		return nil, filename, "changed outside Neovim"
	end

	-- A touch with identical bytes can refresh the comparison stamp. Keep
	-- the mtime from the last native read/write for its timestamp check.
	state.native_mtime = previous.native_mtime
	disk_state[bufid] = state
	disk_conflict_notified[bufid] = nil
	return state, filename
end

config.buffer.refresh_if_content_unchanged = function(bufid)
	local state = current_state(current_buf(bufid))
	return state ~= nil and state.content ~= nil
end

config.buffer.disk_changed = function(bufid)
	local state, filename, reason = current_state(current_buf(bufid))
	return state == nil, filename, reason
end

config.buffer.notify_disk_conflict = function(bufid, action, reason)
	bufid = (bufid == nil or bufid == 0) and vim.api.nvim_get_current_buf() or bufid

	if disk_conflict_notified[bufid] then
		return
	end

	local filename = vim.api.nvim_buf_get_name(bufid)
	local reason_text = ""
	if not config.str.empty(reason) then
		reason_text = " (" .. reason .. ")"
	end

	disk_conflict_notified[bufid] = true
	vim.notify(
		(action or "Write")
			.. " skipped"
			.. reason_text
			.. ". Reload or compare before writing: "
			.. display_path(filename),
		vim.log.levels.WARN
	)
end

local function requires_compressed_write(bufid)
	if vim.b[bufid].uncompressOk ~= nil then
		return true
	end
	local suffix = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufid), ":e")
	return suffix ~= "" and vim.fn.exists("#gzip#BufWritePost#*." .. suffix) == 1
end

local function write_eligible(bufid, limit_size)
	if not vim.api.nvim_buf_is_valid(bufid) or not vim.api.nvim_buf_is_loaded(bufid) then
		return false
	end
	local bo = vim.bo[bufid]
	-- Some automatic saves run in non-nested events. A stock compressed-file
	-- write needs its post hook for the real on-disk representation.
	if
		not bo.modified
		or not bo.modifiable
		or bo.readonly
		or bo.buftype ~= ""
		or requires_compressed_write(bufid)
		or (limit_size and bo.filetype == "NvimTree")
	then
		return false
	end
	local ok, _, stat = config.buffer.file_target(bufid)
	return ok and not (limit_size and stat and stat.size > max_tracked_file_size)
end

config.buffer.writable = function(bufid)
	return write_eligible(current_buf(bufid), true)
end

config.buffer.savable = function(bufid)
	return config.buffer.writable(bufid)
end

-- This is called by the last BufWritePre handler for a guarded native write.
config.buffer.recheck_guarded_write = function(bufid)
	local guard = guarded_writes[bufid]
	if not guard then
		return false
	end
	local state, filename, reason = current_state(bufid)
	if
		not same_snapshot(guard.state, state)
		or vim.bo[bufid].readonly
		or (state.stamp and vim.fn.filewritable(filename) ~= 1)
	then
		guard.reason = reason or "the write target changed before saving"
		return false
	end
	return true
end

config.buffer.safe_update = function(action, require_savable, bufid)
	action = action or "Write"
	bufid = current_buf(bufid)
	if guarded_writes[bufid] or not write_eligible(bufid, require_savable ~= false) then
		return false
	end

	local guard = {}
	local ok, saved = pcall(vim.api.nvim_buf_call, bufid, function()
		local before = save_number(bufid)
		local state, filename, reason = current_state(bufid)
		guard.state, guard.reason = state, reason
		if not guard.state or (guard.state.stamp and vim.fn.filewritable(filename) ~= 1) then
			return false
		end

		guarded_writes[bufid] = guard
		-- A Vimscript exception aborts the write even on releases where an
		-- error from a Lua BufWritePre callback is only reported.
		guard.autocmd = vim.api.nvim_create_autocmd("BufWritePre", {
			buffer = bufid,
			command = "if !v:lua.config.buffer.recheck_guarded_write("
				.. bufid
				.. ") | throw 'Guarded write cancelled' | endif",
		})

		-- Keep the native timestamp check except when we have already checked
		-- a timestamp-only change against the exact saved bytes.
		vim.api.nvim_cmd({
			cmd = "update",
			bang = guard.state.mtime ~= guard.state.native_mtime,
			mods = { silent = true },
		}, {})

		if
			not vim.api.nvim_buf_is_loaded(bufid)
			or save_number(bufid) <= before
			or vim.api.nvim_buf_get_name(bufid) ~= filename
		then
			return false
		end
		if not guard.post_seen then
			-- An immediate write in a non-nested event has no BufWritePost.
			record_native_write(bufid)
		end
		local written, _, post_reason = current_state(bufid)
		if not written then
			-- A post-write hook or concurrent writer superseded this save.
			-- Keep the local text pending instead of treating it as saved.
			vim.bo[bufid].modified = true
			guard.reason = post_reason
			return false
		end
		return not vim.bo[bufid].modified
	end)
	if guard.autocmd then
		pcall(vim.api.nvim_del_autocmd, guard.autocmd)
	end
	guarded_writes[bufid] = nil
	pending_writes[bufid] = nil

	if guard.reason then
		if vim.api.nvim_buf_is_valid(bufid) then
			config.buffer.notify_disk_conflict(bufid, action, guard.reason)
		end
		return false
	end
	if not ok then
		vim.notify(action .. " failed: " .. tostring(saved), vim.log.levels.ERROR)
		return false
	end
	return saved
end

-- returns true or false on work buffer check
config.buffer.work = function(bufid)
	if
		vim.fn.buflisted(bufid) == 1
		and vim.fn.bufloaded(bufid) == 1
		and not config.str.empty(vim.fn.bufname(bufid))
		and vim.bo[bufid].buftype == ""
	then
		return true
	end
	return false
end

-- navigate to next buffer
config.buffer.next = function()
	if not config.buffer.work(vim.fn.bufnr("%")) then
		return -- Exit if the current buffer is not a work buffer
	end

	local current_bufnr = vim.fn.bufnr("%")
	local next_bufnr = current_bufnr

	repeat
		next_bufnr = (next_bufnr % vim.fn.bufnr("$")) + 1
		if next_bufnr == current_bufnr then
			return -- Avoid infinite loop if no other valid buffer is found
		end
	until config.buffer.work(next_bufnr)

	vim.api.nvim_command("buffer " .. next_bufnr)
end

-- navigate to previous buffer
config.buffer.previous = function()
	if not config.buffer.work(vim.fn.bufnr("%")) then
		return -- Exit if the current buffer is not a work buffer
	end

	local current_bufnr = vim.fn.bufnr("%")
	local prev_bufnr = current_bufnr

	repeat
		prev_bufnr = prev_bufnr - 1
		if prev_bufnr < 1 then
			prev_bufnr = vim.fn.bufnr("$")
		end
		if prev_bufnr == current_bufnr then
			return -- Avoid infinite loop if no other valid buffer is found
		end
	until config.buffer.work(prev_bufnr)

	vim.api.nvim_command("buffer " .. prev_bufnr)
end

-- unload (close) all open buffers except current one
config.buffer.unloadall = function()
	local current_bufnr = vim.fn.bufnr("%")
	local buffers_to_delete = {}

	for bufid = 1, vim.fn.bufnr("$") do
		if bufid ~= current_bufnr and vim.api.nvim_buf_is_loaded(bufid) and config.buffer.work(bufid) then
			table.insert(buffers_to_delete, bufid)
		end
	end

	for _, bufid in ipairs(buffers_to_delete) do
		local saved = true
		if vim.api.nvim_buf_is_loaded(bufid) and vim.bo[bufid].modified then
			saved = config.buffer.safe_update("Close buffer", false, bufid)
		end
		if vim.api.nvim_buf_is_loaded(bufid) then
			if not saved or vim.bo[bufid].modified then
				vim.notify(
					"Kept unsaved buffer: " .. display_path(vim.api.nvim_buf_get_name(bufid)),
					vim.log.levels.WARN
				)
			else
				vim.api.nvim_buf_delete(bufid, { force = false })
			end
		end
	end

	-- Increase the delay slightly
	vim.defer_fn(function()
		vim.cmd("redraw!")
	end, 300) -- delay of 200 milliseconds
end

-- unload current buffer
config.buffer.unload = function()
	local bufid = vim.api.nvim_get_current_buf()
	local saved = not vim.bo[bufid].modified or config.buffer.safe_update("Close buffer", false, bufid)
	if not vim.api.nvim_buf_is_loaded(bufid) then
		return true
	end
	if not saved or vim.bo[bufid].modified then
		vim.notify("Buffer has unsaved changes; save or explicitly use :bd! to discard them.", vim.log.levels.WARN)
		return false
	end
	vim.api.nvim_buf_delete(bufid, { force = false })
	return true
end

config.buffer.strip = function()
	local target_ok = config.buffer.file_target(0)
	if not target_ok or vim.bo.buftype ~= "" or not vim.bo.modifiable or vim.bo.readonly then
		vim.notify("Strip skipped: buffer is not a writable regular file.", vim.log.levels.WARN)
		return
	end
	if requires_compressed_write(vim.api.nvim_get_current_buf()) then
		vim.notify("Strip skipped: use :write for compressed files.", vim.log.levels.WARN)
		return
	end

	local changed, _, reason = config.buffer.disk_changed(0)
	if changed then
		config.buffer.notify_disk_conflict(0, "Strip", reason)
		return
	end

	-- Save the current cursor position, window view, and mode
	local winid = vim.api.nvim_get_current_win()
	local bufid = vim.api.nvim_win_get_buf(winid)
	local pos = vim.api.nvim_win_get_cursor(winid)
	local view = vim.fn.winsaveview()
	local mode = vim.api.nvim_get_mode().mode

	-- Ensure we are in normal mode (exit insert mode)
	vim.cmd.normal({ args = { vim.api.nvim_replace_termcodes("<Esc>", true, false, true) }, bang = true })

	-- Strip trailing whitespace, clear search highlighting, convert to Unix line endings, and save
	vim.cmd("%s/\\s\\+$//e")
	vim.cmd('let @/=""')
	if vim.bo.fileformat ~= "unix" then
		vim.bo.fileformat = "unix"
	end

	local saved = true
	if vim.bo.modified then
		saved = config.buffer.safe_update("Strip", false, bufid)
	end

	-- Restore the original window view and cursor position
	if vim.api.nvim_win_is_valid(winid) and vim.api.nvim_win_get_buf(winid) == bufid then
		vim.api.nvim_win_call(winid, function()
			vim.fn.winrestview(view)
			local row = math.min(pos[1], vim.api.nvim_buf_line_count(bufid))
			local line = vim.api.nvim_buf_get_lines(bufid, row - 1, row, false)[1] or ""
			vim.api.nvim_win_set_cursor(winid, { row, math.min(pos[2], #line) })
		end)
	end

	-- Restore insert mode if that was the original mode
	if
		mode:sub(1, 1) == "i"
		and vim.api.nvim_get_current_win() == winid
		and vim.api.nvim_get_current_buf() == bufid
	then
		vim.cmd("startinsert")
	end

	if not saved then
		return
	end
end

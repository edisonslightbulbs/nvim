local M = {}
local endpoint = "http://127.0.0.1:11434"
local model = "qwen2.5-coder:14b"
local local_request = "--nvim-local-ollama"
local transport_configured = false

local function isolate_transport()
	if transport_configured then
		return
	end
	local job = require("plenary.job")
	local new = job.new
	function job:new(options)
		local args = options.args
		if args and vim.tbl_contains(args, local_request) then
			assert(args[#args] == endpoint .. "/api/chat", "Unexpected Ollama destination")
			local curl = vim.fn.exepath(vim.fn.has("win32") == 1 and "curl.exe" or "curl")
			assert(curl ~= "", "Ollama requires curl")
			options = vim.tbl_extend("force", options, {
				command = curl,
				-- Plenary builds its own prefix before adapter arguments. Curl
				-- only ignores ambient configuration when this is first.
				args = vim.list_extend(
					{ "--disable" },
					vim.tbl_filter(function(arg)
						return arg ~= local_request
					end, args)
				),
			})
		end
		return new(self, options)
	end
	transport_configured = true
end

function M.adapter()
	isolate_transport()
	return require("codecompanion.adapters").extend("ollama", {
		env = {
			url = function()
				return endpoint
			end,
		},
		raw = { local_request, "--no-location", "--noproxy", "*", "--proto", "=http" },
		schema = {
			model = {
				default = model,
				choices = { [model] = { opts = { can_use_tools = true, has_vision = false } } },
			},
		},
	})
end

local function visual_context()
	local mode = vim.fn.mode()
	local first, last = vim.fn.getpos("v"), vim.fn.getpos(".")
	local options = { type = mode }
	local lines = vim.fn.getregion(first, last, options)
	if #lines == 0 then
		return nil
	end
	local positions = vim.fn.getregionpos(first, last, vim.tbl_extend("force", options, { eol = true }))
	local start_pos, end_pos = positions[1][1], positions[#positions][2]
	local start_col = mode == "V" and 1 or start_pos[3]

	local context = require("codecompanion.utils.context").get(vim.api.nvim_get_current_buf())
	context.lines = lines
	context.code = table.concat(lines, "\n")
	context.start_line, context.end_line = start_pos[2], end_pos[2]
	context.start_col = start_col
	context.end_col = #lines[#lines] + (#lines == 1 and start_col - 1 or 0)
	context.is_visual, context.is_normal = true, false
	context.mode = "v"
	local last_line = vim.api.nvim_buf_get_lines(context.bufnr, context.end_line - 1, context.end_line, true)[1]
	local contiguous = mode == "V"
		or (mode == "v" and start_pos[4] == 0 and end_pos[4] == 0 and context.end_col <= #last_line)
	return context, contiguous
end

local function accepts_rectangle(action)
	return action.interaction == "chat"
		or (action.interaction == "inline" and action.opts and action.opts.placement == "new")
end

function M.selection(alias)
	local context, contiguous = visual_context()
	if not context then
		return
	end
	local actions = require("codecompanion.action_palette")
	local action = actions.resolve_from_alias(alias, context)
	if not action then
		vim.notify("AI prompt unavailable: " .. alias, vim.log.levels.WARN)
		return
	end
	if not contiguous and not accepts_rectangle(action) then
		vim.notify("This AI prompt requires a contiguous selection.", vim.log.levels.WARN)
		return
	end
	actions.resolve(action, context)
end

function M.actions()
	local context, contiguous = visual_context()
	local actions = require("codecompanion.action_palette")
	if context and contiguous then
		actions.launch(context)
	elseif context then
		actions.launch_picker(vim.tbl_filter(accepts_rectangle, actions.set_items(context)), {
			context = context,
			resolve = actions.resolve,
			validate = actions.validate,
		})
	end
end

function M.toggle()
	local window = { layout = "float", width = 0.85, height = 0.85 }
	local mode = vim.fn.mode()
	if mode == "v" or mode == "V" or mode == "\022" then
		local context = visual_context()
		if context then
			require("codecompanion.interactions.chat").toggle({ context = context, window_opts = window })
		end
	else
		require("codecompanion").toggle({ window_opts = window })
	end
end

return M

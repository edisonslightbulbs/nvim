local script = assert(vim.uv.fs_realpath(arg[0]))
local checkout = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(script)))
local config_path = vim.fn.stdpath("config")
local config_dir = vim.uv.fs_realpath(config_path)
assert(config_dir and vim.fs.normalize(config_dir) == checkout, "Clone this repository into " .. config_path)
assert(vim.env.NEOVIM_NO_PROVISION ~= "1", "Provisioning is disabled for this profile")

local missing = {}
local windows = vim.fn.has("win32") == 1
local required = windows and { "git" } or { "git", "curl", "sh", "tar", "unzip", "node", "npm", "rg", "jq", "make" }
for _, tool in ipairs(required) do
	if vim.fn.executable(tool) ~= 1 then
		table.insert(missing, tool)
	end
end
if
	not windows
	and not vim.iter({ "cc", "gcc", "clang" }):any(function(tool)
		return vim.fn.executable(tool) == 1
	end)
then
	table.insert(missing, "a C compiler (cc, gcc, or clang)")
end
assert(#missing == 0, "Install the missing system prerequisites: " .. table.concat(missing, ", "))

vim.env.NEOVIM_EXPLICIT_PROVISION = "1"
vim.o.loadplugins = true
vim.cmd.source(vim.fs.joinpath(checkout, "init.lua"))

local failures = {}
local python = require("custom.python")
for _, tool in ipairs(python.tool_keys()) do
	print("Checking " .. tool .. " ...")
	local executable, err = python.ensure(tool)
	if not executable then
		table.insert(failures, tool .. ": " .. tostring(err))
	end
end

print("Checking Mason packages and Tree-sitter parsers ...")
local ok, err = pcall(config.packages.provision)
if not ok then
	table.insert(failures, tostring(err))
end
assert(#failures == 0, "Neovim bootstrap incomplete:\n" .. table.concat(failures, "\n"))
print("Neovim bootstrap complete. Start a new Neovim session to use the provisioned tools.")

local curated_spell = require("custom.spell").runtime
local pins = require("plugins.pins")

pins.setup({
	-- enhancements
	{ "folke/which-key.nvim", event = "VeryLazy", cmd = "WhichKey" }, -- Display possible keybindings

	-- theme
	{
		"Mofiqul/vscode.nvim",
		lazy = false,
		priority = 1000,
		config = function()
			require("plugins.colorschemes.vscode")
		end,
	},

	{
		"nvim-tree/nvim-web-devicons",
		lazy = false,
		priority = 900,
		config = function()
			require("nvim-web-devicons").setup({ default = true })
		end,
	},

	{
		"echasnovski/mini.nvim",
		lazy = true,
		version = false,
		config = function()
			require("mini.icons").setup()
		end,
	},

	-- status line and airline
	{
		"vim-airline/vim-airline",
		dependencies = {
			"nvim-tree/nvim-web-devicons",
			"vim-airline/vim-airline-themes",
		},
		config = function()
			require("plugins.airline")
		end,
	},

	-- navigation
	{
		"nvim-tree/nvim-tree.lua", -- File explorer
		dependencies = {
			"nvim-tree/nvim-web-devicons",
		},
		config = function()
			require("plugins.nvimtree")
		end,
	},
	{
		"nvim-telescope/telescope.nvim", -- Fuzzy finder
		cmd = "Telescope",
		dependencies = {
			"nvim-lua/plenary.nvim",
		},
		init = function()
			require("plugins.telescope")
		end,
		config = true,
	},

	-- terminal integration
	{
		"akinsho/toggleterm.nvim", -- Toggle terminal in Neovim
		cmd = {
			"ToggleTerm",
			"ToggleTermToggleAll",
			"ToggleTermSendVisualLines",
			"ToggleTermSendVisualSelection",
			"ToggleTermSendCurrentLine",
			"ToggleTermSetName",
			"TermExec",
			"TermNew",
			"TermSelect",
		},
		config = function()
			require("plugins.toggleterm")
		end,
	},

	-- git
	"tpope/vim-fugitive", -- Git integration

	-- formatting and editing
	{
		"stevearc/conform.nvim", -- Autoformatting support
		cmd = { "Format", "ConformInfo" },
		dependencies = { "mason-org/mason.nvim" },
		config = function()
			require("plugins.conform")
		end,
	},
	{
		"tpope/vim-surround",
		config = function()
			require("plugins.surround")
		end,
	},
	"tpope/vim-repeat", -- Enable repeating supported plugin commands with "."
	{
		"yggdroot/indentline",
		init = function()
			require("plugins.indentline")
		end,
	},
	"raimondi/delimitmate", -- Autocompletion for delimiters like brackets

	-- intellisense and LSP (Language Server Protocol)
	{
		"nvim-treesitter/nvim-treesitter", -- Syntax highlighting
		branch = "master", -- This configuration uses the legacy configs API.
		config = function()
			require("plugins.treesitter").setup()
		end,
	},

	-- markdown rendering
	{
		"MeanderingProgrammer/render-markdown.nvim",
		ft = { "markdown", "codecompanion" },
		dependencies = {
			"nvim-treesitter/nvim-treesitter",
			"echasnovski/mini.nvim",
			"nvim-tree/nvim-web-devicons",
		},
		opts = {
			file_types = { "markdown", "codecompanion" },
			heading = {
				sign = false,
				icons = {},
			},
		},
	},

	-- local model support
	{
		"olimorris/codecompanion.nvim",
		version = "^19.0.0",
		cmd = {
			"CodeCompanion",
			"CodeCompanionActions",
			"CodeCompanionChat",
			"CodeCompanionCmd",
		},

		-- ;ac  toggle AI chat as floating window
		-- ;ab  ask about current buffer
		-- ;ai  inline ask about current buffer
		-- ;ae  explain selected code
		-- ;af  fix selected code
		-- ;at  generate tests for selected code
		-- ;aa  action palette, fallback only
		keys = {
			{
				"<leader>ac",
				function()
					require("plugins.ai").toggle()
				end,
				mode = { "n", "x" },
				desc = "ai chat",
			},
			{
				"<leader>ab",
				function()
					vim.ui.input({ prompt = "AI buffer: " }, function(input)
						if not input or input == "" then
							return
						end

						vim.api.nvim_cmd({
							cmd = "CodeCompanionChat",
							args = { "#{buffer} " .. input },
						}, {})
					end)
				end,
				mode = "n",
				desc = "ai buffer chat",
			},
			{
				"<leader>ai",
				function()
					vim.ui.input({ prompt = "AI inline: " }, function(input)
						if not input or input == "" then
							return
						end

						vim.api.nvim_cmd({
							cmd = "CodeCompanion",
							args = { "#{buffer} " .. input },
						}, {})
					end)
				end,
				mode = "n",
				desc = "ai inline",
			},
			{
				"<leader>ae",
				function()
					require("plugins.ai").selection("explain")
				end,
				mode = "x",
				desc = "ai explain selection",
			},
			{
				"<leader>af",
				function()
					require("plugins.ai").selection("fix")
				end,
				mode = "x",
				desc = "ai fix selection",
			},
			{
				"<leader>at",
				function()
					require("plugins.ai").selection("tests")
				end,
				mode = "x",
				desc = "ai tests selection",
			},
			{
				"<leader>aa",
				"<cmd>CodeCompanionActions<CR>",
				mode = "n",
				desc = "ai actions",
			},
			{
				"<leader>aa",
				function()
					require("plugins.ai").actions()
				end,
				mode = "x",
				desc = "ai actions",
			},
		},

		dependencies = {
			"nvim-lua/plenary.nvim",
			"nvim-treesitter/nvim-treesitter",
		},
		opts = {
			adapters = {
				http = {
					opts = {
						show_model_choices = false,
					},
					ollama = function()
						return require("plugins.ai").adapter()
					end,
				},
			},
			interactions = {
				chat = {
					adapter = "ollama",
				},
				inline = {
					adapter = "ollama",
				},
				cmd = {
					adapter = "ollama",
				},
			},
		},
	},

	-- Mason core
	{
		"mason-org/mason.nvim",
		version = "^2.0.0",
		config = function()
			require("mason").setup()
			if vim.fn.has("win32") == 1 then
				require("plugins.windows_tools").setup_mason()
			end
		end,
	},

	-- Mason → LSP bridge
	{
		"mason-org/mason-lspconfig.nvim",
		dependencies = "mason-org/mason.nvim",
		version = "^2.0.0",
		-- Setup is owned by plugins.lspconfig, after nvim-lspconfig is on rtp.
	},

	-- Core LSP config
	{
		"neovim/nvim-lspconfig",
		dependencies = {
			{ "folke/neoconf.nvim", opts = { live_reload = false } }, -- Keep vim.lsp.config as the settings owner.
			"mason-org/mason.nvim",
			"mason-org/mason-lspconfig.nvim",
			"hrsh7th/cmp-nvim-lsp",
		},
		config = function()
			require("plugins.lspconfig")
		end,
	},

	-- Snippets
	{
		"L3MON4D3/LuaSnip", -- Snippet engine
		cmd = { "LuaSnipUnlinkCurrent", "LuaSnipListAvailable" },
		build = pins.build_luasnip,
		dependencies = { "rafamadriz/friendly-snippets" },
		config = function()
			require("plugins.luasnip")
		end,
	},

	-- Autocompletion engine
	{
		"hrsh7th/nvim-cmp", -- Autocompletion
		event = { "InsertEnter", "CmdlineEnter" },
		cmd = "CmpStatus",
		dependencies = {
			"hrsh7th/cmp-path", -- Completion for file paths
			"hrsh7th/cmp-buffer", -- Completion for text within buffers
			"hrsh7th/cmp-cmdline", -- Completion for command line
			"hrsh7th/cmp-nvim-lsp", -- LSP source for nvim-cmp
			"hrsh7th/cmp-nvim-lua",
			"saadparwaiz1/cmp_luasnip",
			"L3MON4D3/LuaSnip",
			"onsails/lspkind.nvim",
		},
		config = function()
			require("plugins.cmp")
		end,
	},

	-- editing / text-objects / alignment
	{
		"junegunn/vim-easy-align",
		lazy = false,
		keys = {
			-- start EasyAlign in either mode with `ga`
			{ "ga", "<Plug>(EasyAlign)", mode = { "n", "x" } },
		},
		init = function()
			-- optional: tweak how the "=" delimiter behaves
			vim.g.easy_align_delimiters = {
				["="] = {
					pattern = "=",
					left_margin = 0,
					right_margin = 1, -- keep one space after =
					ignore_groups = { "String", "Comment" },
				},
			}
		end,
	},

	-- LSP and completion extensions
	"nvim-lua/lsp-status.nvim", -- LSP status in the status line

	-- Lua utilities
	{ "dstein64/vim-startuptime", cmd = "StartupTime" }, -- Measure startup time
}, {
	rocks = { enabled = false }, -- None of these plugins needs LuaRocks.
	performance = { rtp = { paths = curated_spell and { curated_spell } or {} } },
})

config.packages.setup()

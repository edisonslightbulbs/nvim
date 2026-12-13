# Seamless Neovim setup 🍻

Lua configuration for completion, language servers, formatting, snippets,
navigation, Git, guarded autosave, and optional local AI.

## Requirements

Use Neovim 0.11.3–0.11.x for the pinned Tree-sitter API.

Before first launch, install Git, Node.js/npm, ripgrep, a C compiler, and Make.
Use `jq` for JSON formatting, `curl` for local AI, and a Nerd Font for icons.
Bootstrapping `uv` requires `curl` and `sh` on Unix or Windows PowerShell.

## Getting started

Place this checkout at `stdpath('config')`. Startup installs plugins from
[`lazy-lock.json`](lazy-lock.json). To upgrade, run `:Lazy update`, then
`:ExportPluginPins`. Review the exported file and copy it to `lazy-lock.json`
before restarting.
`;pu` refreshes Mason formatters and managed Tree-sitter parsers.

`:UvToolsInstall provider` installs the private Python 3.12 provider. Restart
to enable it. `:Format` provisions private formatters on first use. Mason manages
most language servers. Pyright defaults to the project's native `.venv`. From
a Python buffer, use `:PyrightTrustProject` to permit interpreter execution.

Personal spelling and undo changes live in `stdpath('state')`.
See [spell dictionary sources](spell/SOURCES.md) for bundled resources.

## Configuration map

| Area | Canonical configuration |
| --- | --- |
| Plugins and optional Ollama integration | [`lua/plugins/init.lua`](lua/plugins/init.lua), [`lua/plugins/ai.lua`](lua/plugins/ai.lua) |
| Language servers | [`lua/plugins/lspconfig.lua`](lua/plugins/lspconfig.lua) |
| Formatting | [`lua/plugins/conform.lua`](lua/plugins/conform.lua) |
| Private Python tools | [`lua/custom/python.lua`](lua/custom/python.lua) |
| Key bindings | [`lua/keybinds`](lua/keybinds) |

The optional AI commands expect Ollama at `http://127.0.0.1:11434` with the
`qwen2.5-coder:14b` model.

## Checks

To provision a dedicated profile, set `XDG_DATA_HOME`, `XDG_STATE_HOME`, and
`XDG_CACHE_HOME` to `PROFILE/data`, `PROFILE/state`, and `PROFILE/cache` when
starting Neovim. After startup installs finish, run `;pu`. For
[integration](tests/integration.lua), install all [private tools](lua/custom/python.lua)
with `:UvToolsInstall` (Tab completes names) and add `jq` to PATH.

Run from this checkout in your usual shell. The [runner](tests/run.lua) uses
`PROFILE/data/nvim` on Unix or `PROFILE/data/nvim-data` on Windows, with temporary
config and state and provisioning disabled.

```sh
nvim --headless -u NONE -l tests/run.lua check PROFILE
nvim --headless -u NONE -l tests/run.lua integration PROFILE
```

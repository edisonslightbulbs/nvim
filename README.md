# Seamless Neovim setup 🍻

Completion, language servers, formatting, snippets, navigation, Git, guarded
autosave, and optional local AI.

## Bootstrap

**Windows x64:** From PowerShell with Git for Windows on `PATH`:

```powershell
git clone https://github.com/edisonslightbulbs/nvim.git "$env:LOCALAPPDATA\nvim"
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$env:LOCALAPPDATA\nvim\utils\bootstrap.ps1"
```

The script uses a compatible Neovim or installs a private copy and prints its
launch command. Missing tools go into Neovim's data directory, without changing
system `PATH` or requiring administrator rights.

**Ubuntu:** Put the checkout at `stdpath('config')` (normally `~/.config/nvim`).
Use Neovim 0.11.3–0.11.x, Git, curl, tar, unzip, Node.js/npm, ripgrep, jq, a C
compiler, and Make. From the checkout, run:

```sh
nvim --headless -u NONE -i NONE -n -l utils/bootstrap.lua
```

Online bootstrap installs pinned plugins, parsers, language servers, formatters,
and the Python provider. Icons use a Nerd Font.

## Usage

Run `:Lazy update`, then `:ExportPluginPins`. Review and copy the exported pins
to `lazy-lock.json`.
`;pu` refreshes Mason formatters and managed Tree-sitter parsers.

Use `:Format` to format. Pyright uses the project's native Python environment;
run `:PyrightTrustProject` in a Python buffer to permit interpreter execution.
Building TeX projects still requires a LaTeX toolchain with `latexmk`.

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

Optional AI uses an existing Ollama at `http://127.0.0.1:11434` with
`qwen2.5-coder:14b`. Bootstrap does not start a service or download the model.

## Checks

Bootstrap a separate checkout with `XDG_CONFIG_HOME`, `XDG_DATA_HOME`,
`XDG_STATE_HOME`, and `XDG_CACHE_HOME` pointing at `PROFILE/config`,
`PROFILE/data`, `PROFILE/state`, and `PROFILE/cache`. From the source checkout,
run the suites with that profile's data; the [runner](tests/run.lua) supplies
temporary config and state. If bootstrap installed a portable editor, use its
printed executable path in place of `nvim`.

```sh
nvim --headless -u NONE -i NONE -l tests/autosave.lua
nvim --headless -u NONE -l tests/run.lua check PROFILE
nvim --headless -u NONE -l tests/run.lua integration PROFILE
```

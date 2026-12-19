$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

if ($env:NEOVIM_NO_PROVISION -eq '1') {
    throw 'Provisioning is disabled for this profile.'
}
$arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
if ($arch -ne 'AMD64') {
    throw 'This Windows bootstrap supports x64 Windows.'
}
if (!(Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue)) {
    throw 'Git for Windows must be on PATH.'
}

$app = if ($env:NVIM_APPNAME) { $env:NVIM_APPNAME } else { 'nvim' }
$configHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { $env:LOCALAPPDATA }
$config = Join-Path $configHome $app
$checkout = Split-Path -Parent $PSScriptRoot
if ([IO.Path]::GetFullPath($config) -ne [IO.Path]::GetFullPath($checkout)) {
    throw "Clone this repository into $config."
}

function Test-NvimVersion($exe) {
    if (!$exe -or !(Test-Path -LiteralPath $exe -PathType Leaf)) {
        return $false
    }
    $version = & $exe --version
    return ($LASTEXITCODE -eq 0 -and $version[0] -match '^NVIM v0\.11\.([0-9]+)\s*$' -and [int]$Matches[1] -ge 3)
}

$installed = Get-Command nvim.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$nvim = $installed.Source
if (!(Test-NvimVersion $nvim)) {
    $dataHome = if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { $env:LOCALAPPDATA }
    $root = Join-Path (Join-Path $dataHome "$app-data") 'bootstrap'
    $target = Join-Path $root 'nvim-win64'
    $nvim = Join-Path $target 'bin\nvim.exe'
    if (!(Test-NvimVersion $nvim)) {
        if (Test-Path -LiteralPath $target) {
            throw "Inspect the existing Neovim installation at $target before retrying."
        }
        $null = [IO.Directory]::CreateDirectory($root)
        $stage = Join-Path $root ([IO.Path]::GetRandomFileName())
        $null = [IO.Directory]::CreateDirectory($stage)
        try {
            $archive = Join-Path $stage 'nvim-win64.zip'
            Write-Host 'Downloading Neovim v0.11.7 for Windows x64.'
            & "$env:SystemRoot\System32\curl.exe" --disable --fail --silent --show-error --location `
                --proto '=https' --proto-redir '=https' --connect-timeout 15 --retry 2 --retry-all-errors `
                --retry-max-time 120 --max-time 120 --output $archive `
                'https://github.com/neovim/neovim/releases/download/v0.11.7/nvim-win64.zip'
            if ($LASTEXITCODE -ne 0) { throw "Neovim download failed (exit $LASTEXITCODE)." }
            if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne
                '7b10e6e08b14bf256422b72cfe706ef0452fd9c0a40e138426e1af09803d697f') {
                throw 'Neovim download failed SHA-256 verification.'
            }
            Expand-Archive -LiteralPath $archive -DestinationPath $stage
            $unpacked = Join-Path $stage 'nvim-win64'
            if (!(Test-NvimVersion (Join-Path $unpacked 'bin\nvim.exe'))) {
                throw 'The verified Neovim archive did not produce a usable editor.'
            }
            # Windows may still hold the extracted binaries open briefly after the probe.
            for ($attempt = 1; ; $attempt++) {
                try {
                    [IO.Directory]::Move($unpacked, $target)
                    break
                } catch [IO.IOException], [UnauthorizedAccessException] {
                    if ($attempt -ge 25 -or (Test-Path -LiteralPath $target) -or
                        !(Test-Path -LiteralPath $unpacked -PathType Container)) { throw }
                    Start-Sleep -Milliseconds 200
                }
            }
        } finally {
            Remove-Item -LiteralPath $stage -Recurse
        }
    }
}

& $nvim --headless -u NONE -i NONE -n -l (Join-Path $PSScriptRoot 'bootstrap.lua')
if ($LASTEXITCODE -ne 0) { throw "Neovim bootstrap failed (exit $LASTEXITCODE)." }
Write-Host "Launch Neovim with: & '$($nvim.Replace("'", "''"))'"

$ErrorActionPreference = 'Stop'
# Capture every native exit code explicitly, including on PowerShell 7.
$PSNativeCommandUseErrorActionPreference = $false

function Find-Chocolatey {
    $command = Get-Command choco.exe -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($command) {
        return $command.Source
    }

    $roots = @($env:ChocolateyInstall)
    if ($env:ProgramData) {
        $roots += Join-Path $env:ProgramData 'chocolatey'
    }
    foreach ($root in $roots) {
        if ($root) {
            $candidate = Join-Path $root 'bin\choco.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                return $candidate
            }
        }
    }
}

$choco = Find-Chocolatey
if (!$choco) {
    Write-Host 'Installing Chocolatey from its official bootstrap.'
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $installer = Invoke-WebRequest -UseBasicParsing -Uri 'https://community.chocolatey.org/install.ps1'
    & ([ScriptBlock]::Create($installer.Content))
    $choco = Find-Chocolatey
    if (!$choco) {
        throw 'Chocolatey bootstrap did not produce choco.exe.'
    }
}

# Mason owns the editor's StyLua install. UV owns the editor's Python tools.
$packages = @(
    'git', 'make', 'nodejs', 'yarn', 'pnpm', 'ruby', 'graphicsmagick',
    'ripgrep', 'fd', 'jq', 'mingw', 'llvm', 'texlive', 'golang'
)
foreach ($package in $packages) {
    & $choco install $package -y --use-package-exit-codes
    $status = $LASTEXITCODE
    if ($status -in 1641, 3010) {
        Write-Warning "$package installed and requires a restart. Rerun after restarting to complete provisioning."
        exit $status
    }
    if ($status -ne 0) {
        Write-Error -ErrorAction Continue "Chocolatey could not install $package (exit $status)."
        exit $status
    }
}

Write-Host 'All listed packages installed successfully.'

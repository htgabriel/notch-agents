# Installs from a clone, on Windows. Options: .\install.ps1 --help
# (keep this file ASCII: Windows PowerShell 5 reads files without a BOM as ANSI)
$ErrorActionPreference = 'Stop'
if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
  Write-Host 'Node.js 20.6 or newer is required: https://nodejs.org'; exit 1
}
node (Join-Path $PSScriptRoot 'setup.js') @args
exit $LASTEXITCODE

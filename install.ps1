# Windows. Options: .\install.ps1 --help
# (keep this file ASCII: Windows PowerShell 5 reads files without a BOM as ANSI)
$ErrorActionPreference = 'Stop'
if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
  Write-Host 'Node.js 20.6 or newer is required: https://nodejs.org'; exit 1
}
if ([version]((node -v).TrimStart('v')) -lt [version]'20.6.0') {
  Write-Host "Node $(node -v) is too old; install 20.6 or newer: https://nodejs.org"; exit 1
}
node (Join-Path $PSScriptRoot 'setup.js') @args
exit $LASTEXITCODE

# temppath integration helper for PowerShell.
# Add this line to your PowerShell profile (works even under AllSigned execution policy):
#   Invoke-Expression (Get-Content -Raw -LiteralPath "C:\path\to\temppath\shell\temppath.ps1")

$temppathRoot = if ($env:TEMPPATH_DIR) { $env:TEMPPATH_DIR } else { Join-Path $env:TEMP 'path' }
$temppathIntegration = Join-Path $temppathRoot '.temppath\integration.ps1'
if (Test-Path $temppathIntegration) {
    Invoke-Expression (Get-Content -Raw -LiteralPath $temppathIntegration)
}
Remove-Variable temppathRoot, temppathIntegration -ErrorAction SilentlyContinue

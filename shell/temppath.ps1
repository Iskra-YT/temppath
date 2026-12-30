# temppath integration helper for PowerShell.
# Add this line to your PowerShell profile:
#   . "C:\path\to\temppath\shell\temppath.ps1"

$temppathRoot = if ($env:TEMPPATH_DIR) { $env:TEMPPATH_DIR } else { Join-Path $env:TEMP 'path' }
$temppathIntegration = Join-Path $temppathRoot '.temppath\integration.ps1'
if (Test-Path $temppathIntegration) {
    . $temppathIntegration
}
Remove-Variable temppathRoot, temppathIntegration -ErrorAction SilentlyContinue

<#
.SYNOPSIS
  Switch the planted bugs between their broken and fixed versions.
.EXAMPLE
  .\bugs\toggle.ps1 -Bug all -State broken    # reset everything before a recording
.EXAMPLE
  .\bugs\toggle.ps1 -Bug 2 -State fixed       # apply one fix (fallback if live editing goes wrong)
#>
param(
    [Parameter(Mandatory)][ValidateSet('1', '2', '3', '4', 'all')][string]$Bug,
    [Parameter(Mandatory)][ValidateSet('broken', 'fixed')][string]$State
)
$root = Split-Path $PSScriptRoot -Parent
$bugDirs = Get-ChildItem $PSScriptRoot -Directory |
    Where-Object { $Bug -eq 'all' -or $_.Name -like "$Bug-*" }

foreach ($dir in $bugDirs) {
    $source = Join-Path $dir.FullName $State
    Get-ChildItem $source -Recurse -File | ForEach-Object {
        $relative = $_.FullName.Substring($source.Length + 1)
        Copy-Item $_.FullName (Join-Path $root $relative) -Force
        Write-Host ("{0,-24} {1,-40} -> {2}" -f $dir.Name, $relative, $State)
    }
}

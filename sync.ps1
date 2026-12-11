<#
    Copy the working copy into the public repo directory and desensitize it.

    Usage:
      pwsh -File .\sync.ps1

    -Source  working copy (default: ../warpgate-patch)
    -Target  public repo directory (default: this script's directory)

    The replacement map is read from <Source>\desensitize.local.json when it
    exists, otherwise from desensitize.example.json in this repo. The local
    map holds the real addresses and is never committed.

    NOTE: this file intentionally contains ASCII only. Windows PowerShell 5.1
    reads .ps1 files as ANSI unless they carry a UTF-8 BOM, so non-ASCII
    comments can corrupt the parser.
#>
[CmdletBinding()]
param(
    [string]$Source,
    [string]$Target
)

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $Target) { $Target = $here }
if (-not $Source) { $Source = Join-Path (Split-Path -Parent $here) 'warpgate-patch' }

$mapFile = Join-Path $Source 'desensitize.local.json'
if (-not (Test-Path $mapFile)) { $mapFile = Join-Path $Target 'desensitize.example.json' }
if (-not (Test-Path $mapFile)) { throw "no replacement map found ($mapFile)" }

$map = Get-Content $mapFile -Raw -Encoding UTF8 | ConvertFrom-Json
$replacements = [ordered]@{}
foreach ($prop in $map.PSObject.Properties) {
    if ($prop.Name -like '_*') { continue }
    $replacements[$prop.Name] = $prop.Value
}
Write-Host ("using map: " + $mapFile + " (" + $replacements.Count + " rules)")

function ConvertTo-Public {
    param([string]$Text)
    foreach ($k in $replacements.Keys) { $Text = $Text.Replace($k, $replacements[$k]) }
    return $Text
}

# files that are synced (README.md is hand written and kept in this repo)
$files = @(
    'wg-patch.js',
    'reapply.sh',
    'deploy.ps1',
    'selftest.html',
    'selftest.js',
    'decode_trace.py'
)

foreach ($f in $files) {
    $src = Join-Path $Source $f
    if (-not (Test-Path $src)) { Write-Warning "skip (missing): $f"; continue }
    $text = [IO.File]::ReadAllText($src, [Text.Encoding]::UTF8)
    $dst = Join-Path $Target $f
    [IO.File]::WriteAllText($dst, (ConvertTo-Public $text), (New-Object Text.UTF8Encoding($false)))
    Write-Host "synced $f"
}

# local-test/: code is copied as is, only local paths need desensitizing
$ltSource = Join-Path $Source 'local-test'
$ltTarget = Join-Path $Target 'local-test'
New-Item -ItemType Directory -Force -Path $ltTarget | Out-Null
foreach ($f in @('run.ps1', 'test.html', 'test2.html', 'test3.html', 'README.md')) {
    $src = Join-Path $ltSource $f
    if (-not (Test-Path $src)) { Write-Warning "skip (missing): local-test/$f"; continue }
    $text = [IO.File]::ReadAllText($src, [Text.Encoding]::UTF8)
    $dst = Join-Path $ltTarget $f
    [IO.File]::WriteAllText($dst, (ConvertTo-Public $text), (New-Object Text.UTF8Encoding($false)))
    Write-Host "synced local-test/$f"
}

Write-Host 'done - review before committing:'
Write-Host ('  git -C "' + $Target + '" status --short')

<#
    部署 warpgate web 终端补丁到 router（OpenWrt / QWRT）。

    用法：
      pwsh -File .\deploy.ps1              # 上传补丁源码并触发重建
      pwsh -File .\deploy.ps1 -VerifyOnly  # 只做线上校验

    注意：这台路由器的 dropbear 不支持 scp/sftp 子系统，所以用 base64 经 stdin 传文件。
#>
[CmdletBinding()]
param(
    [string]$Host_ = 'router',
    [string]$PatchDir = '/www/wg-patch',
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

function Send-Base64File {
    param([string]$Local, [string]$Remote)
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($Local))
    $lines = [regex]::Matches($b64, '.{1,76}') | ForEach-Object { $_.Value }
    $tmp = [IO.Path]::GetTempFileName()
    [IO.File]::WriteAllText($tmp, ($lines -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { Get-Content $tmp | & ssh -o BatchMode=yes -o ConnectTimeout=20 $Host_ "base64 -d -i > $Remote" } finally { $ErrorActionPreference = $prev }
    Remove-Item $tmp -Force
    $localMd5 = (Get-FileHash -Algorithm MD5 $Local).Hash.ToLower()
    $remoteMd5 = (& ssh -o BatchMode=yes $Host_ "md5sum $Remote | cut -d' ' -f1").Trim()
    if ($localMd5 -ne $remoteMd5) {
        throw "MD5 mismatch for $Remote : local=$localMd5 remote=$remoteMd5"
    }
    Write-Host "  uploaded $Remote (md5 $localMd5)"
}

function Invoke-Remote {
    param([string]$Script)
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Script))
    # nginx writes "syntax is ok" to stderr -> with ErrorActionPreference=Stop the
    # whole deploy would abort on that harmless message
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & ssh -o BatchMode=yes -o ConnectTimeout=20 $Host_ "echo $b64 | base64 -d | sh" } finally { $ErrorActionPreference = $prev }
}

if (-not $VerifyOnly) {
    Write-Host '== upload patch sources =='
    & ssh -o BatchMode=yes $Host_ "mkdir -p $PatchDir"
    Send-Base64File -Local (Join-Path $here 'wg-patch.js') -Remote "$PatchDir/wg-patch.js"
    Send-Base64File -Local (Join-Path $here 'reapply.sh')  -Remote "$PatchDir/reapply.sh"
    Send-Base64File -Local (Join-Path $here 'selftest.html') -Remote "$PatchDir/selftest.html"
    Send-Base64File -Local (Join-Path $here 'selftest.js') -Remote "$PatchDir/selftest.js"
    & ssh -o BatchMode=yes $Host_ "chmod 755 $PatchDir/reapply.sh"

    Write-Host '== rebuild patched assets and reload nginx =='
    Invoke-Remote "sh $PatchDir/reapply.sh --force"
}

Write-Host '== verify live assets =='
$base = 'https://ssh.example.com/@warpgate/assets/'
$js = (Invoke-WebRequest -Uri ($base + 'xterm-DjUtgNOr.js') -TimeoutSec 60 -UseBasicParsing).Content
$css = (Invoke-WebRequest -Uri ($base + 'wrap-0bjQAV0S.css') -TimeoutSec 60 -UseBasicParsing).Content

# The patch must start on its own line. If it is glued to the trailing
# "//# sourceMappingURL=..." comment the block comment never opens, the rest of
# the patch is parsed as code and the whole bundle fails with
# "SyntaxError: Unexpected token '*'" -> the terminal route renders a black
# screen. This check is the one that was missing when that happened.
$patchOnOwnLine = $js -match "(?m)^/\* ===== warpgate web-terminal patch"

# Parse the bundle as an ES module: catches any syntax error before the browser
# hits it.
$tmpJs = Join-Path ([IO.Path]::GetTempPath()) ('wg-xterm-' + [guid]::NewGuid().ToString('N') + '.mjs')
[IO.File]::WriteAllText($tmpJs, $js, [Text.UTF8Encoding]::new($false))
$parseOk = $true
$parseErr = ''
try {
    $node = (Get-Command node -ErrorAction SilentlyContinue).Source
    if (-not $node) { $parseOk = 'skipped (no node)' }
    else {
        $out = & $node --check $tmpJs 2>&1
        if ($LASTEXITCODE -ne 0) { $parseOk = $false; $parseErr = ($out | Out-String).Trim() }
    }
} finally { Remove-Item $tmpJs -Force -ErrorAction SilentlyContinue }

[pscustomobject]@{
    jsBytes          = $js.Length
    jsHasPatch       = $js -match 'wg-patch'
    jsExportIntact   = $js -match 'export\{ns as t\}'
    jsPatchOwnLine   = $patchOnOwnLine
    jsParsesAsModule = $parseOk
    jsParseError     = $parseErr
    cssUsesLocalFont = $css -match 'local\("Cascadia Mono"\)'
    cssStillWebfont  = $css -match 'CaskaydiaCove'
} | Format-List

if ($patchOnOwnLine -ne $true) {
    throw 'patch is not on its own line - the served bundle would be broken'
}
if ($parseOk -eq $false) {
    throw "served bundle does not parse: $parseErr"
}

# End-to-end check (browser): open https://ssh.example.com/wg-selftest.html
# It loads the live xterm bundle from the live origin and shows a terminal with
# an aligned table; the page's console prints the three functional results.
Write-Host '== end-to-end: open https://ssh.example.com/wg-selftest.html to confirm the live terminal =='


<#
    本地对照测试：同一个模拟脚本分别跑"上游原版 xterm"和"打过补丁的 xterm"，
    用来证明语音重复的根因和补丁效果（不需要麦克风）。

    用法：
      pwsh -File .\run.ps1
#>
[CmdletBinding()]
param(
    [int]$Port = 8898,
    [string]$Edge = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$patch = Join-Path (Split-Path -Parent $here) 'wg-patch.js'

if (-not (Test-Path $Edge)) { throw "edge not found: $Edge" }

# 1) build the two bundles
Copy-Item (Join-Path $here 'xterm-upstream.js') (Join-Path $here 'xterm-orig.js') -Force
$orig = [IO.File]::ReadAllText((Join-Path $here 'xterm-upstream.js'))
$patched = $orig.TrimEnd("`n") + "`n" + [IO.File]::ReadAllText($patch)
[IO.File]::WriteAllText((Join-Path $here 'xterm-patched.js'), $patched, (New-Object Text.UTF8Encoding($false)))

# 2) serve
$proc = Start-Process -WindowStyle Hidden -FilePath 'python' -PassThru `
    -ArgumentList '-m', 'http.server', "$Port", '--directory', $here `
    -RedirectStandardOutput (Join-Path $here 'server.log') -RedirectStandardError (Join-Path $here 'server.err')
Start-Sleep -Seconds 2

try {
    $ud = Join-Path $here 'edge-profile'
    foreach ($page in @('test.html', 'test2.html', 'test3.html')) {
        foreach ($bundle in @('xterm-orig.js', 'xterm-patched.js')) {
            $out = Join-Path $here ("dump_" + $page + "_" + $bundle + ".txt")
            # cache buster: the browser must not reuse a previously cached bundle
            $cb = [DateTime]::UtcNow.Ticks
            $p = Start-Process -FilePath $Edge -WindowStyle Hidden -PassThru `
                -ArgumentList '--headless', '--disable-gpu', '--no-first-run', "--user-data-dir=$ud",
                '--virtual-time-budget=8000', '--dump-dom',
                "http://127.0.0.1:$Port/$page`?bundle=$bundle&cb=$cb" `
                -RedirectStandardOutput $out -RedirectStandardError "$out.err"
            $p.WaitForExit(45000) | Out-Null
            if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
            Start-Sleep -Seconds 1
            $html = Get-Content $out -Raw -Encoding UTF8
            $m = [regex]::Match($html, '(?s)<pre id="out">(.*?)</pre>')
            Write-Host "=== $page / $bundle ==="
            if ($m.Success) { Write-Host $m.Groups[1].Value.Trim() } else { Write-Host 'NO RESULT' }
        }
    }
} finally {
    if ($proc) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
    # headless Edge leaves helper processes behind; they would keep the caller's
    # output pipe open and make the script look like it hangs
    Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like "*$ud*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

# Runs the tigr_mmdb tests from a clean checkout.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\run_tests.ps1 [-Daomai PATH] [-RealDb FILE.mmdb]
#                                                                           [-BytesUtil DIR] [-Rust] [-NoLinux]
# 1. golden test, Windows x64 native build: tests/data/*.tsv were written by Go maxminddb-golang v2
# 2. robustness test (damaged and hand made databases, float and address helpers)
# 3. the same two tests built for Linux x64 and run in WSL (skipped with -NoLinux or without WSL)
# 4. -RealDb FILE: Go writes a TSV for 6000 addresses of that database (needs Go), Tigr must match it
# 5. -Rust: tests/golden/rust_check compares the Rust maxminddb crate with the Go rows (needs cargo)
# 6. legacy 0.1 test through `daomai run` when tigr_bytesutil is found (-BytesUtil DIR, default ..\tigr_bytesutil)
param([string]$Daomai = $(if ($env:DAOMAI) { $env:DAOMAI } else { 'daomai' }),
      [string]$RealDb = '', [string]$BytesUtil = '', [switch]$Rust, [switch]$NoLinux)
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('tigr_mmdb-tests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $tmp | Out-Null
Set-Location $root
$fail = 0
$paths = @('--path', $root, '--path', "$root\tests")
$realTsv = ''
if ($RealDb -ne '') {
    if (Get-Command go -ErrorAction SilentlyContinue) {
        $realTsv = Join-Path $tmp 'real.tsv'
        Push-Location "$root\tests\golden"
        go run . real $RealDb 6000 $realTsv
        if ($LASTEXITCODE -ne 0) { $fail++; $realTsv = '' }
        Pop-Location
    } else { Write-Host 'SKIP real database: Go not found' }
}
function Test-WslReady { if (-not (Get-Command wsl -ErrorAction SilentlyContinue)) { return $false }; wsl.exe -e true 2>$null | Out-Null; return ($LASTEXITCODE -eq 0) }
function Wsl-Path([string]$p) { $d = $p.Substring(0, 1).ToLower(); '/mnt/' + $d + $p.Substring(2).Replace('\', '/') }

Write-Host '== test_golden (windows-x64 native)'
& $Daomai build tests\test_golden.tg @paths -o "$tmp\tg.exe"
if ($LASTEXITCODE -ne 0) { $fail++ } else {
    $a = @('data=tests/data'); if ($realTsv -ne '') { $a += "real=$RealDb"; $a += "realtsv=$realTsv" }
    & "$tmp\tg.exe" @a; if ($LASTEXITCODE -ne 0) { $fail++ }
}
Write-Host '== test_robust (windows-x64 native)'
& $Daomai build tests\test_robust.tg @paths -o "$tmp\tr.exe"
if ($LASTEXITCODE -ne 0) { $fail++ } else { & "$tmp\tr.exe" data=tests/data; if ($LASTEXITCODE -ne 0) { $fail++ } }

if (-not $NoLinux -and (Test-WslReady)) {
    $lp = @('--path', "$root\tests\select_linux", '--path', $root, '--path', "$root\tests")
    Write-Host '== test_golden (linux-x64 native, WSL)'
    & $Daomai build tests\test_golden.tg --target=linux @lp -o "$tmp\tg_linux"
    if ($LASTEXITCODE -ne 0) { $fail++ } else {
        $extra = ''
        if ($realTsv -ne '') { $extra = ' real=' + (Wsl-Path $RealDb) + ' realtsv=' + (Wsl-Path $realTsv) }
        wsl -- bash -c ("cd '" + (Wsl-Path $root) + "' && timeout 900 '" + (Wsl-Path "$tmp\tg_linux") + "' data=tests/data" + $extra)
        if ($LASTEXITCODE -ne 0) { $fail++ }
    }
    Write-Host '== test_robust (linux-x64 native, WSL)'
    & $Daomai build tests\test_robust.tg --target=linux @lp -o "$tmp\tr_linux"
    if ($LASTEXITCODE -ne 0) { $fail++ } else {
        wsl -- bash -c ("cd '" + (Wsl-Path $root) + "' && timeout 900 '" + (Wsl-Path "$tmp\tr_linux") + "' data=tests/data")
        if ($LASTEXITCODE -ne 0) { $fail++ }
    }
}

if ($Rust) {
    Write-Host '== rust_check (Rust maxminddb crate against the Go rows)'
    if (Get-Command cargo -ErrorAction SilentlyContinue) {
        Push-Location "$root\tests\golden\rust_check"
        cargo build --release
        if ($LASTEXITCODE -ne 0) { $fail++ } else {
            foreach ($n in 'v4_24', 'v4_28', 'v4_32', 'v6_24', 'v6_28', 'v6_32', 'v6only_28', 'v6noalias_24', 'bigstr_24', 'floats_28') {
                & target\release\mmdb_rust_check.exe "$root\tests\data\$n.mmdb" "$root\tests\data\$n.tsv"
                if ($LASTEXITCODE -ne 0) { $fail++ }
            }
            if ($realTsv -ne '') { & target\release\mmdb_rust_check.exe $RealDb $realTsv 2000; if ($LASTEXITCODE -ne 0) { $fail++ } }
        }
        Pop-Location
    } else { Write-Host 'SKIP rust_check: cargo not found' }
}

if ($BytesUtil -eq '' -and (Test-Path "$root\..\tigr_bytesutil")) { $BytesUtil = (Resolve-Path "$root\..\tigr_bytesutil").Path }
if ($BytesUtil -ne '') {
    Write-Host '== legacy test_mmdb (daomai run)'
    & $Daomai run --path $BytesUtil --path "$BytesUtil\bytes_utils\exports" --path $root tests\test_mmdb.tg | Select-Object -Last 4
} else { Write-Host 'SKIP legacy test: tigr_bytesutil not found' }

Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
if ($fail -gt 0) { Write-Host "FAILED: $fail"; exit 1 }
Write-Host 'ALL PASSED'

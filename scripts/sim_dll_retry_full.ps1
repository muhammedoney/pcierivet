# Copyright 2026 Rivet contributors
# Verilator: slow or lost Acks until the retry buffer is full, for the 64-,
# 128- and 256-bit transmitters. The three widths run in parallel.

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Irtl/pcie_ctrl/dll -Ithird_party/ref/common_cells/include -Wno-fatal -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-PINMISSING -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-UNOPTFLAT -Wno-PINCONNECTEMPTY -Wno-MULTIDRIVEN -Wno-BLKSEQ"
$Files = (Get-Content rtl/filelist_core.f | Where-Object { $_ -match "pcie_ctrl/(rivet_pkg|dll/.*)\.sv" }) -join " "
$Sources = "--assert --timing $Files RAM tb/smoke/rivet_dll_retry_full_tb.sv --top-module rivet_dll_retry_full_tb"
$Ram = (Get-ChildItem rtl -Recurse -Filter *.sv | Where-Object { Select-String -Path $_.FullName -Pattern "^module rivet_ram_lane4" -Quiet } | Select-Object -First 1)
$Sources = $Sources -replace "RAM", ($Ram.FullName.Substring($Root.Length + 1) -replace "\\", "/")

# The receiver prints one line per frame. Keep the bench's lines only.
$Cmd = "set -o pipefail; rc=0; pids=(); for w in 64 128 256; do (d=OUT_`$w; rm -rf `$d; verilator --binary $Warn $Sources -GDW=`$w -Mdir `$d -o tb > `$d.build 2>&1 || { tail -20 `$d.build; exit 1; }; `$d/tb | sed '/TLP RX eop/d') & pids+=(`$!); done; for p in `${pids[@]}; do wait `$p || rc=1; done; exit `$rc"
if (Get-Command verilator -ErrorAction SilentlyContinue) {
  New-Item -ItemType Directory -Force build | Out-Null
  bash -c ($Cmd -replace "OUT", "build/dll_retry_full")
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Tmp = Join-Path $env:TEMP "rivet_dll_retry_full.sh"
  [IO.File]::WriteAllText($Tmp, "cd '$WslRoot'`n" + ($Cmd -replace "OUT", "/tmp/rivet_dll_retry_full") + "`n")
  wsl -e bash (wsl wslpath -a ($Tmp -replace '\\', '/'))
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_dll_retry_full_tb" }
Write-Host "PASS: rivet_dll_retry_full_tb (64, 128, 256)"

# Copyright 2026 Rivet contributors
# Verilator: random frames, errors and backpressure through rivet_dll_tlp_rx

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-BLKSEQ"
$Sources = "--assert rtl/pcie_ctrl/rivet_pkg.sv rtl/pcie_ctrl/dll/rivet_dll_tlp_rx.sv tb/smoke/rivet_dll_tlp_rx_tb.sv --top-module rivet_dll_tlp_rx_tb"

# The receiver prints one line per frame. Keep the result lines only.
if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/dll_tlp_rx"
  & verilator --binary $Warn.Split(" ") $Sources.Split(" ") -Mdir $Out -o dll_tlp_rx
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "dll_tlp_rx") | Where-Object { $_ -notmatch "TLP RX eop" }
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_dll_tlp_rx"
  wsl -e bash -lc "set -o pipefail; cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o dll_tlp_rx && $Out/dll_tlp_rx | sed '/TLP RX eop/d'"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_dll_tlp_rx_tb" }
Write-Host "PASS: rivet_dll_tlp_rx_tb"

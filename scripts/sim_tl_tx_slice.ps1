# Copyright 2026 Rivet contributors
# Verilator: TL TX register slice: random handshakes, order and throughput

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-SYNCASYNCNET"
$Sources = "+incdir+rtl/pcie_ctrl rtl/pcie_ctrl/tl/rivet_tl_tx_slice.sv tb/smoke/rivet_tl_tx_slice_tb.sv --top-module rivet_tl_tx_slice_tb"

if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/tl_tx_slice"
  & verilator --binary $Warn.Split(" ") $Sources.Split(" ") -Mdir $Out -o tl_tx_slice
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "tl_tx_slice")
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_tl_tx_slice"
  wsl -e bash -lc "cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o tl_tx_slice && $Out/tl_tx_slice"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: tl_tx_slice_tb" }
Write-Host "PASS: tl_tx_slice_tb"

# Copyright 2026 Rivet contributors
# Verilator: 128b/130b packet receiver

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -Wno-BLKSEQ -Wno-SYNCASYNCNET -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-PINMISSING -Wno-GENUNNAMED -Wno-fatal"
$Inc = "+incdir+rtl/pcie_ctrl +incdir+third_party/ref/common_cells/include"
$Sources = "-f rtl/filelist_core.f tb/smoke/rivet_mac_rx_blk_tb.sv --top-module rivet_mac_rx_blk_tb"

if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/rx_blk"
  & verilator --binary $Warn.Split(" ") $Inc.Split(" ") $Sources.Split(" ") -Mdir $Out -o rx_blk
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "rx_blk")
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_rx_blk"
  wsl -e bash -lc "cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Inc $Sources -Mdir $Out -o rx_blk && $Out/rx_blk"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rx_blk_tb" }
Write-Host "PASS: rx_blk_tb"

# Copyright 2026 Rivet contributors
# Verilator: EQ TS1 and EQ TS2 through the 8b/10b training-set receiver

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-BLKSEQ -Wno-PINCONNECTEMPTY -Wno-PINMISSING"
$Sources = "--assert rtl/pcie_ctrl/rivet_pkg.sv rtl/pcie_ctrl/dll/rivet_dll_tlp_rx16.sv rtl/pcie_ctrl/mac/rivet_mac_os_rx.sv tb/smoke/rivet_mac_os_rx_eq_tb.sv --top-module rivet_mac_os_rx_eq_tb"

if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/os_rx_eq"
  & verilator --binary $Warn.Split(" ") $Sources.Split(" ") -Mdir $Out -o os_rx_eq
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "os_rx_eq")
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_os_rx_eq"
  wsl -e bash -lc "cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o os_rx_eq && $Out/os_rx_eq"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_mac_os_rx_eq_tb" }
Write-Host "PASS: rivet_mac_os_rx_eq_tb"

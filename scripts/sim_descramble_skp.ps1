# Copyright 2026 Rivet contributors
# Verilator: SKP sets of 1 to 5 symbols through the 8b/10b descrambler

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-BLKSEQ -Wno-PINCONNECTEMPTY"
$Sources = "--assert rtl/pcie_ctrl/rivet_pkg.sv rtl/pcie_ctrl/mac/rivet_mac_descrambler.sv tb/smoke/rivet_mac_descramble_skp_tb.sv --top-module rivet_mac_descramble_skp_tb"

if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/descramble_skp"
  & verilator --binary $Warn.Split(" ") $Sources.Split(" ") -Mdir $Out -o descramble_skp
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "descramble_skp") | Where-Object { $_ -notmatch "TLP RX eop" }
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_descramble_skp"
  wsl -e bash -lc "set -o pipefail; cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o descramble_skp && $Out/descramble_skp | sed '/TLP RX eop/d'"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_mac_descramble_skp_tb" }
Write-Host "PASS: rivet_mac_descramble_skp_tb"

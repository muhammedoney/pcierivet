# Copyright 2026 Rivet contributors
# Verilator: Completer Completion in the PG213 layout at 64 and 256 bits

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-PINMISSING -Wno-UNOPTFLAT -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -Wno-MULTIDRIVEN -Wno-BLKSEQ -Wno-SYNCASYNCNET -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY"
$Rtl = "rtl/pcie_ctrl/rivet_pkg.sv rtl/pcie_ctrl/tl/rivet_tl_cc.sv rtl/pcie_ctrl/tl/rivet_tl_cc256.sv tb/smoke/rivet_tl_cc_pg213_tb.sv --top-module rivet_tl_cc_pg213_tb"

$Fail = @()
$WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
foreach ($W in 64, 256) {
  $Out = "/tmp/rivet_tl_cc_pg213_$W"
  wsl -e bash -lc "cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Rtl -GW=$W -Mdir $Out -o tb > $Out.build.log 2>&1 || { tail -30 $Out.build.log; exit 1; }; $Out/tb"
  if ($LASTEXITCODE -ne 0) { $Fail += $W }
}
if ($Fail.Count -ne 0) { Write-Error "FAIL: tl_cc_pg213_tb W=$($Fail -join ',')" }
Write-Host "PASS: tl_cc_pg213_tb"

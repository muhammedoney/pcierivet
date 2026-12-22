# Copyright 2026 Rivet contributors
# Verilator: rivet_ltssm when a link does not hold at 5.0 GT/s

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-BLKSEQ -Wno-PINMISSING -Wno-ENUMVALUE"
$Sources = "--assert rtl/pcie_ctrl/rivet_pkg.sv rtl/pcie_ctrl/mac/rivet_mac_timer.sv rtl/pcie_ctrl/mac/rivet_ltssm.sv tb/smoke/rivet_ltssm_rate_tb.sv --top-module rivet_ltssm_rate_tb"

if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/ltssm_rate"
  & verilator --binary $Warn.Split(" ") $Sources.Split(" ") -Mdir $Out -o ltssm_rate
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "ltssm_rate")
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_ltssm_rate"
  wsl -e bash -lc "cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o ltssm_rate && $Out/ltssm_rate"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_ltssm_rate_tb" }
Write-Host "PASS: rivet_ltssm_rate_tb"

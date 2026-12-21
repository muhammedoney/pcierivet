# Copyright 2026 Rivet contributors
# Verilator: LTSSM dwell counter for the ILA triggers (fpga/common/rivet_ltssm_dwell.sv)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-SYNCASYNCNET"
$Inc = "+incdir+third_party/ref/common_cells/include"
$Sources = "$Inc fpga/common/rivet_ltssm_dwell.sv tb/fpga/rivet_ltssm_dwell_tb.sv --top-module rivet_ltssm_dwell_tb"

if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/ltssm_dwell"
  & verilator --binary $Warn.Split(" ") $Sources.Split(" ") -Mdir $Out -o ltssm_dwell
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "ltssm_dwell")
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_ltssm_dwell"
  wsl -e bash -lc "cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o ltssm_dwell && $Out/ltssm_dwell"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_ltssm_dwell_tb" }
Write-Host "PASS: rivet_ltssm_dwell_tb"

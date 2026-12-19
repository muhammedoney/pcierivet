# Copyright 2026 Rivet contributors
# Verilator: BAR0 debug register page (fpga/common/rivet_dbg_regs.sv)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-SYNCASYNCNET"
$Inc = "+incdir+third_party/ref/common_cells/include"
$Sources = "$Inc -f rtl/filelist_cdc.f fpga/common/rivet_dbg_regs.sv tb/fpga/rivet_dbg_regs_tb.sv --top-module rivet_dbg_regs_tb"

if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/dbg_regs"
  & verilator --binary $Warn.Split(" ") $Sources.Split(" ") -Mdir $Out -o dbg_regs
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "dbg_regs")
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_dbg_regs"
  wsl -e bash -lc "cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o dbg_regs && $Out/dbg_regs"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_dbg_regs_tb" }
Write-Host "PASS: rivet_dbg_regs_tb"

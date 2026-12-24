# Copyright 2026 Rivet contributors
# Verilator: link equalization at 8.0 GT/s, both port roles, with a model of the partner and the PHY

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-BLKSEQ -Wno-PINCONNECTEMPTY -Wno-PINMISSING"
$Sources = "--assert rtl/pcie_ctrl/rivet_pkg.sv rtl/pcie_ctrl/mac/rivet_mac_timer.sv rtl/pcie_ctrl/mac/rivet_ltssm.sv rtl/pcie_ctrl/mac/rivet_mac_eq.sv tb/common/rivet_eq_model_pkg.sv tb/smoke/rivet_mac_eq_tb.sv --top-module rivet_mac_eq_tb"

# MODE and LANES of each run.
$Runs = "0_4", "0_2", "0_1", "1_4"
if (Get-Command verilator -ErrorAction SilentlyContinue) {
  foreach ($Run in $Runs) {
    $Mode, $Lanes = $Run.Split("_")
    $Out = Join-Path $Root "build/mac_eq_$Run"
    & verilator --binary $Warn.Split(" ") $Sources.Split(" ") "-GMODE=$Mode" "-GLANES=$Lanes" -Mdir $Out -o mac_eq
    if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
    & (Join-Path $Out "mac_eq")
    if ($LASTEXITCODE -ne 0) { break }
  }
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_mac_eq"
  # The four builds do not share files, so they run at the same time.
  wsl -e bash -lc "cd '$WslRoot' && rm -rf ${Out}_* && for r in $($Runs -join ' '); do (verilator --binary $Warn $Sources -GMODE=`${r%_*} -GLANES=`${r#*_} -j 4 -Mdir ${Out}_`$r -o mac_eq && ${Out}_`$r/mac_eq; echo `$? > ${Out}_`$r.rc) > ${Out}_`$r.log 2>&1 & done; wait; cat ${Out}_*.log; ! grep -qv '^0`$' ${Out}_*.rc -h"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_mac_eq_tb" }
Write-Host "PASS: rivet_mac_eq_tb"

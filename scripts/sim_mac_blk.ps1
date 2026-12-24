# Copyright 2026 Rivet contributors
# Verilator: ordered sets and scrambling at 8.0 and 16.0 GT/s, transmit and receive

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-BLKSEQ -Wno-PINCONNECTEMPTY -Wno-PINMISSING"
$Sources = "--assert rtl/pcie_ctrl/rivet_pkg.sv rtl/pcie_ctrl/dll/rivet_dll_tlp_rx16.sv rtl/pcie_ctrl/mac/rivet_mac_os_tx.sv rtl/pcie_ctrl/mac/rivet_mac_scrambler.sv rtl/pcie_ctrl/mac/rivet_mac_pipe_adapter.sv rtl/pcie_ctrl/mac/rivet_mac_descrambler.sv rtl/pcie_ctrl/mac/rivet_mac_os_rx.sv tb/common/rivet_blk_model_pkg.sv tb/smoke/rivet_mac_blk_tb.sv --top-module rivet_mac_blk_tb"

# GEN, LANES and ACTIVE of each run: an x4 build also links at x2 and x1.
$Runs = "3_4_4", "3_2_2", "3_1_1", "3_4_2", "3_4_1", "4_4_4", "4_4_2", "4_4_1"
if (Get-Command verilator -ErrorAction SilentlyContinue) {
  foreach ($Run in $Runs) {
    $Gen, $Lanes, $Active = $Run.Split("_")
    $Out = Join-Path $Root "build/mac_blk_$Run"
    & verilator --binary $Warn.Split(" ") $Sources.Split(" ") "-GGEN=$Gen" "-GLANES=$Lanes" "-GACTIVE=$Active" -Mdir $Out -o mac_blk
    if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
    & (Join-Path $Out "mac_blk")
    if ($LASTEXITCODE -ne 0) { break }
  }
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_mac_blk"
  # The builds do not share files, so they run at the same time.
  wsl -e bash -lc "cd '$WslRoot' && rm -rf ${Out}_* && for r in $($Runs -join ' '); do (verilator --binary $Warn $Sources -GGEN=`${r%%_*} -GLANES=`${r:2:1} -GACTIVE=`${r##*_} -j 2 -Mdir ${Out}_`$r -o mac_blk && ${Out}_`$r/mac_blk; echo `$? > ${Out}_`$r.rc) > ${Out}_`$r.log 2>&1 & done; wait; cat ${Out}_*.log; ! grep -qv '^0`$' ${Out}_*.rc -h"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_mac_blk_tb" }
Write-Host "PASS: rivet_mac_blk_tb"

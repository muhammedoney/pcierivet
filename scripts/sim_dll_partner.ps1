# Copyright 2026 Rivet contributors
# Verilator: rivet_dll against a link partner that injects a bad TLP, or runs
# ahead in flow control initialization, for the 64-, 128- and 256-bit receivers

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Ithird_party/ref/common_cells/include -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-PINMISSING -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-PINCONNECTEMPTY -Wno-BLKSEQ"

foreach ($W in 64, 128, 256) {
  $Sources = "--assert rtl/pcie_ctrl/rivet_pkg.sv rtl/pcie_ctrl/dll/*.sv tb/smoke/rivet_dll_partner_tb.sv --top-module rivet_dll_partner_tb -DRIVET_TB_TL_W=$W"
  if (Get-Command verilator -ErrorAction SilentlyContinue) {
    $Out = Join-Path $Root "build/dll_partner_$W"
    $Files = $Sources -replace "rtl/pcie_ctrl/dll/\*\.sv", ((Get-ChildItem rtl/pcie_ctrl/dll/*.sv | ForEach-Object { "rtl/pcie_ctrl/dll/" + $_.Name }) -join " ")
    & verilator --binary $Warn.Split(" ") $Files.Split(" ") -Mdir $Out -o dll_partner
    if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
    & (Join-Path $Out "dll_partner") | Where-Object { $_ -notmatch "TLP RX eop" }
  } else {
    $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
    $Out = "/tmp/rivet_dll_partner_$W"
    wsl -e bash -lc "set -o pipefail; cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o dll_partner && $Out/dll_partner | sed '/TLP RX eop/d'"
  }
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: rivet_dll_partner_tb (TL width $W)" }
}
Write-Host "PASS: rivet_dll_partner_tb (64, 128, 256)"

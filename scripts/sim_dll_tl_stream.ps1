# Copyright 2026 Rivet contributors
# Verilator: dual-DLL multi-beat TL stream (D5)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Warn = "-Wall -Irtl/pcie_ctrl -Ithird_party/ref/common_cells/include -Wno-GENUNNAMED -Wno-PROCASSINIT -Wno-INITIALDLY -Wno-WIDTHEXPAND -Wno-PINMISSING -Wno-SYNCASYNCNET -Wno-DECLFILENAME -Wno-UNUSED -Wno-WIDTHTRUNC -Wno-TIMESCALEMOD -Wno-UNOPTFLAT -Wno-PINCONNECTEMPTY -Wno-MULTIDRIVEN"
$Sources = @"
rtl/pcie_ctrl/rivet_pkg.sv
rtl/pcie_ctrl/dll/rivet_dll_crc16.sv
rtl/pcie_ctrl/dll/rivet_dll_lcrc32.sv
rtl/pcie_ctrl/dll/rivet_dllp_tx.sv
rtl/pcie_ctrl/dll/rivet_dllp_rx.sv
rtl/pcie_ctrl/dll/rivet_dll_fc.sv
rtl/pcie_ctrl/dll/rivet_dll_sm.sv
rtl/pcie_ctrl/dll/rivet_dll_replay.sv
rtl/pcie_ctrl/dll/rivet_dll_tlp_tx.sv
rtl/pcie_ctrl/dll/rivet_dll_tlp_rx.sv
rtl/pcie_ctrl/dll/rivet_dll_tl_pack.sv
rtl/pcie_ctrl/dll/rivet_dll_tx_sf.sv
rtl/pcie_ctrl/dll/rivet_dll_tlp_rx16.sv
rtl/pcie_ctrl/dll/rivet_dll_tl_unpack.sv
rtl/pcie_ctrl/dll/rivet_dll.sv
rtl/pcie_ctrl/tl/rivet_tl_fc_stub.sv
tb/smoke/rivet_dll_tl_stream_tb.sv
--top-module rivet_dll_tl_stream_tb
"@ -replace "`r`n"," " -replace "`n"," "

if (Get-Command verilator -ErrorAction SilentlyContinue) {
  $Out = Join-Path $Root "build/tl_stream"
  & verilator --binary $Warn.Split(" ") $Sources.Split(" ") -Mdir $Out -o tl_stream
  if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: build" }
  & (Join-Path $Out "tl_stream")
} else {
  $WslRoot = (wsl wslpath -a ($Root -replace '\\', '/'))
  $Out = "/tmp/rivet_tl_stream"
  wsl -e bash -lc "cd '$WslRoot' && rm -rf $Out && verilator --binary $Warn $Sources -Mdir $Out -o tl_stream && $Out/tl_stream"
}
if ($LASTEXITCODE -ne 0) { Write-Error "FAIL: dll_tl_stream_tb" }
Write-Host "PASS: dll_tl_stream_tb"

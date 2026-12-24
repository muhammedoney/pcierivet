#Requires -Version 5.1
<#
.SYNOPSIS
  Run PG213 EP example BFM (Questa) — stock Xilinx EP or Rivet+PG239 EP under RP model.

.PARAMETER Dut
  stock | rivet

.PARAMETER Step
  compile | elaborate | simulate | all

.PARAMETER Lanes
  Rivet DUT only: RP advertised / negotiated link width 1|2|4 (EP PHY stays x4).

.PARAMETER Gen
  Rivet DUT only: link speed. 2 (default) trains at 2.5 GT/s and changes to
  5.0 GT/s before the tests; 1 stays at 2.5 GT/s; 3 changes to 8.0 GT/s. Each
  has its own work directory, so they can run side by side. Gen 3 uses the
  examples that scripts/gen_pg213_speed.tcl (gen3) and scripts/gen_pg239_speed.tcl
  make: RIVET_PG213_GEN3_EX and RIVET_PG239_GEN3_EX, by default under
  $HOME\vivado.

.PARAMETER FullEq
  Gen 3 only: AMD's Root Port model leaves out phases 2 and 3 of the link
  equalization. This switch makes it do all phases.

.PARAMETER Reverse
  Rivet DUT only: swap the live serial pairs (x4: 0-3 and 1-2; x2: 0-1).
#>
param(
  [ValidateSet("all", "compile", "elaborate", "simulate")]
  [string]$Step = "all",
  [ValidateSet("stock", "rivet")]
  [string]$Dut = "stock",
  [ValidateSet(1, 2, 4)]
  [int]$Lanes = 4,
  [ValidateSet(1, 2, 3)]
  [int]$Gen = 2,
  [switch]$FullEq,
  [switch]$Reverse,
  [switch]$Gui,
  [switch]$ResetRun
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
Set-Location $RepoRoot

$LocalPaths = Join-Path $RepoRoot "scripts\local_paths.ps1"
if (Test-Path $LocalPaths) { . $LocalPaths }

if (-not $env:QUESTA_HOME) { $env:QUESTA_HOME = "C:\questasim64_2024.1" }
$env:PATH = "$(Join-Path $env:QUESTA_HOME 'win64');$env:PATH"

if (-not $env:RIVET_PG213_EX) {
  $env:RIVET_PG213_EX = Join-Path $RepoRoot "third_party\xilinx_ip\pcie4_uscale_plus_0_ex"
}
if (-not $env:RIVET_PG239_EX) {
  $env:RIVET_PG239_EX = Join-Path $RepoRoot "third_party\xilinx_ip\pcie_phy_0_ex"
}
if (-not $env:RIVET_QUESTA_SIMLIB) {
  $shared = Join-Path $HOME "vivado\pcie_phy_0_ex\pcie_phy_0_ex.cache\compile_simlib\questa"
  $local  = Join-Path $env:RIVET_PG213_EX "pcie4_uscale_plus_0_ex.cache\compile_simlib\questa"
  if (Test-Path (Join-Path $shared "modelsim.ini")) {
    $env:RIVET_QUESTA_SIMLIB = $shared
  } else {
    $env:RIVET_QUESTA_SIMLIB = $local
  }
}

$Ex213   = $env:RIVET_PG213_EX
$Ex239   = $env:RIVET_PG239_EX
if ($Gen -eq 3) {
  if ($Dut -ne "rivet") {
    Write-Error "-Gen 3 is for -Dut rivet. Run the stock 8.0 GT/s example with its own scripts."
    exit 1
  }
  $Ex213 = $(if ($env:RIVET_PG213_GEN3_EX) { $env:RIVET_PG213_GEN3_EX }
             else { Join-Path $HOME "vivado\rivet_pg213_gen3_ex\pcie4_uscale_plus_0_ex" })
  $Ex239 = $(if ($env:RIVET_PG239_GEN3_EX) { $env:RIVET_PG239_GEN3_EX }
             else { Join-Path $HOME "vivado\rivet_phy_gen3_ex\pcie_phy_0_ex" })
}
$SimLib  = $env:RIVET_QUESTA_SIMLIB
$Questa213 = Join-Path $Ex213 "questa"
$BfmRoot = Join-Path $RepoRoot "tb\bfm\pg213_ep"
$WorkDir = Join-Path $BfmRoot $(if ($Gen -eq 2) { "work" } else { "work_gen$Gen" })
if ($FullEq) {
  if ($Gen -ne 3) { Write-Error "-FullEq needs -Gen 3" }
  $WorkDir += "_fulleq"
}

function Fail([string]$Msg) { Write-Error $Msg; exit 1 }
function Require-Path([string]$Path, [string]$Hint) {
  if (-not (Test-Path $Path)) { Fail ("Missing: {0}`n{1}" -f $Path, $Hint) }
}

Require-Path $Ex213 $(if ($Gen -eq 3) { "Run scripts/gen_pg213_speed.tcl (gen3) or set RIVET_PG213_GEN3_EX" }
                      else { "Set RIVET_PG213_EX in scripts/local_paths.ps1" })
Require-Path (Join-Path $Ex213 "imports\board.v") "PG213 example imports/ missing"
if ($Dut -eq "stock") {
  Require-Path $Questa213 "Questa export missing (expect %RIVET_PG213_EX%\questa)"
}
Require-Path (Join-Path $SimLib "modelsim.ini") @"
compile_simlib missing. Reuse PG239 simlib or run:
  .\scripts\compile_simlib_pg239.ps1
"@

if (-not (Get-Command vsim -ErrorAction SilentlyContinue)) {
  Fail "vsim not on PATH"
}

New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

if ($ResetRun) {
  Push-Location $Questa213
  Remove-Item -Recurse -Force questa_lib -ErrorAction SilentlyContinue
  Remove-Item -Force compile.log,elaborate.log,simulate.log,vsim.wlf,transcript -ErrorAction SilentlyContinue
  Pop-Location
  Remove-Item -Recurse -Force (Join-Path $WorkDir "*") -ErrorAction SilentlyContinue
  Write-Host "Reset done."
  exit 0
}

function Invoke-VsimDo([string]$DoFile, [string]$LogFile) {
  $prev = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try {
    & vsim -c -do "do {$DoFile}; quit -f" *> $LogFile
    Get-Content $LogFile | Write-Host
  } finally {
    $ErrorActionPreference = $prev
  }
}

# ---------------------------------------------------------------------------
# Stock: Vivado export flow under %RIVET_PG213_EX%\questa
# ---------------------------------------------------------------------------
if ($Dut -eq "stock") {
  Write-Host "PG213 EX : $Ex213"
  Write-Host "Simlib   : $SimLib"
  Write-Host "Questa   : $Questa213"
  Write-Host "DUT      : stock (Xilinx EP)"

  $SimDoRepo = Join-Path $BfmRoot "questa\simulate.do"
  Copy-Item -Force (Join-Path $SimLib "modelsim.ini") (Join-Path $Questa213 "modelsim.ini")
  Copy-Item -Force $SimDoRepo (Join-Path $Questa213 "simulate.do")

  Push-Location $Questa213
  try {
    if ($Step -eq "all" -or $Step -eq "compile") {
      Write-Host ""
      Write-Host "=== compile (Vivado export compile.do) ==="
      if (Test-Path "questa_lib") { Remove-Item -Recurse -Force "questa_lib" }
      New-Item -ItemType Directory -Force -Path "questa_lib" | Out-Null
      $compile = Get-Content "compile.do" -Raw
      if ($compile -notmatch "(?m)^vlib questa_lib\s*$") {
        $compile = "vlib questa_lib`r`n" + $compile
        Set-Content "compile.do.rivet" -Value $compile -Encoding ASCII
        Invoke-VsimDo "compile.do.rivet" "compile.log"
      } else {
        Invoke-VsimDo "compile.do" "compile.log"
      }
      if (Select-String -Path "compile.log" -Pattern "\*\* Error:" -Quiet) {
        Fail "compile failed - see $Questa213\compile.log"
      }
    }

    if ($Step -eq "all" -or $Step -eq "elaborate") {
      Write-Host ""
      Write-Host "=== elaborate ==="
      Invoke-VsimDo "elaborate.do" "elaborate.log"
      if (Select-String -Path "elaborate.log" -Pattern "\*\* Error:" -Quiet) {
        Fail "elaborate failed - see $Questa213\elaborate.log"
      }
    }

    if ($Step -eq "all" -or $Step -eq "simulate") {
      Write-Host ""
      Write-Host "=== simulate ==="
      if ($Gui) {
        & vsim -do "do {simulate.do}"
      } else {
        Invoke-VsimDo "simulate.do" "simulate.log"
      }
      $log = Join-Path $Questa213 "simulate.log"
      if ((Test-Path $log) -and -not $Gui) {
        $text = Get-Content $log -Raw
        if ($text -match "TEST PASSED|Test Completed Successfully|passed") {
          Write-Host ""
          Write-Host "PASS: stock PG213 EP example"
          Pop-Location
          exit 0
        }
        if ($text -match "TEST FAILED|Simulation timeout") {
          Fail "simulate reported FAIL - see $log"
        }
        Write-Warning "No clear PASS token in simulate.log - inspect $log"
        Pop-Location
        exit 2
      }
    }
  }
  finally {
    Pop-Location
  }

  Write-Host ""
  Write-Host "Done (step=$Step dut=$Dut)."
  exit 0
}

# ---------------------------------------------------------------------------
# Rivet: PG213 RP model + Rivet EP+PG239 under tb/bfm/pg213_ep/work
# ---------------------------------------------------------------------------
Require-Path $Ex239 $(if ($Gen -eq 3) { "Run scripts/gen_pg239_speed.tcl or set RIVET_PG239_GEN3_EX" }
                      else { "Set RIVET_PG239_EX (needed for Rivet EP PHY)" })
Require-Path (Join-Path $Ex239 "imports\sys_clk_gen_ds.v") "PG239 example missing sys_clk_gen_ds"
Require-Path (Join-Path $BfmRoot "rtl\rivet_pg213_board.sv") "Missing rivet_pg213_board.sv"

$Ex239Unix = ((Resolve-Path $Ex239).Path -replace '\\', '/')
$Ex213Unix = ((Resolve-Path $Ex213).Path -replace '\\', '/')
$RepoUnix  = ($RepoRoot.Path -replace '\\', '/')
$WorkUnix  = ($WorkDir -replace '\\', '/')
$Imp213    = "$Ex213Unix/imports"
$Imp239    = "$Ex239Unix/imports"

Write-Host "PG213 EX : $Ex213"
Write-Host "PG239 EX : $Ex239"
Write-Host "Simlib   : $SimLib"
Write-Host "Work     : $WorkDir"
Write-Host "DUT      : rivet (PG213 RP + Rivet EP)"
$RevTag = $(if ($Reverse) { "reversed" } else { "forward" })
Write-Host "Lanes    : x$Lanes $RevTag Gen$Gen (EP PHY fixed x4)"

function New-RivetCompileDo {
  $gtStatic = @(
    "gtwizard_ultrascale_v1_7_bit_sync.v",
    "gtwizard_ultrascale_v1_7_gte4_drp_arb.v",
    "gtwizard_ultrascale_v1_7_gthe4_delay_powergood.v",
    "gtwizard_ultrascale_v1_7_gtye4_delay_powergood.v",
    "gtwizard_ultrascale_v1_7_gthe3_cpll_cal.v",
    "gtwizard_ultrascale_v1_7_gthe3_cal_freqcnt.v",
    "gtwizard_ultrascale_v1_7_gthe4_cpll_cal.v",
    "gtwizard_ultrascale_v1_7_gthe4_cpll_cal_rx.v",
    "gtwizard_ultrascale_v1_7_gthe4_cpll_cal_tx.v",
    "gtwizard_ultrascale_v1_7_gthe4_cal_freqcnt.v",
    "gtwizard_ultrascale_v1_7_gtye4_cpll_cal.v",
    "gtwizard_ultrascale_v1_7_gtye4_cpll_cal_rx.v",
    "gtwizard_ultrascale_v1_7_gtye4_cpll_cal_tx.v",
    "gtwizard_ultrascale_v1_7_gtye4_cal_freqcnt.v",
    "gtwizard_ultrascale_v1_7_gtwiz_buffbypass_rx.v",
    "gtwizard_ultrascale_v1_7_gtwiz_buffbypass_tx.v",
    "gtwizard_ultrascale_v1_7_gtwiz_reset.v",
    "gtwizard_ultrascale_v1_7_gtwiz_userclk_rx.v",
    "gtwizard_ultrascale_v1_7_gtwiz_userclk_tx.v",
    "gtwizard_ultrascale_v1_7_gtwiz_userdata_rx.v",
    "gtwizard_ultrascale_v1_7_gtwiz_userdata_tx.v",
    "gtwizard_ultrascale_v1_7_reset_sync.v",
    "gtwizard_ultrascale_v1_7_reset_inv_sync.v"
  ) | ForEach-Object { ('"{0}/pcie_phy_0_ex.ip_user_files/ipstatic/hdl/{1}"' -f $Ex239Unix, $_) }

  $phyCore = @(
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/ip_0/sim/gtwizard_ultrascale_v1_7_gtye4_channel.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/ip_0/sim/pcie_phy_0_gt_gtye4_channel_wrapper.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/ip_0/sim/gtwizard_ultrascale_v1_7_gtye4_common.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/ip_0/sim/pcie_phy_0_gt_gtye4_common_wrapper.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/ip_0/sim/pcie_phy_0_gt_gtwizard_gtye4.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/ip_0/sim/pcie_phy_0_gt_gtwizard_top.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/ip_0/sim/pcie_phy_0_gt.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_gtwizard_top.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_gt_cdr_ctrl_on_eidle.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_gt_phy_clk.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_gt_phy_rst.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_gt_phy_rxeq.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_gt_phy_txeq.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_gt_phy_wrapper.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_gt_receiver_detect_rxterm.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_sync_cell.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_sync.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_phy_ff_chain.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_phy_pipeline.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/source/pcie_phy_0_core_top.v",
    "pcie_phy_0_ex.gen/sources_1/ip/pcie_phy_0/sim/pcie_phy_0.v"
  ) | ForEach-Object { ('"{0}/{1}"' -f $Ex239Unix, $_) }

  $rpFiles = @(
    ('"{0}/tb/bfm/pg213_ep/rtl/board_common_inc.v"' -f $RepoUnix),
    ('"{0}/pci_exp_usrapp_cfg.v"' -f $Imp213),
    ('"{0}/pci_exp_usrapp_com.v"' -f $Imp213),
    ('"{0}/pci_exp_usrapp_rx.v"' -f $Imp213),
    ('"{0}/pci_exp_usrapp_tx.v"' -f $Imp213),
    ('"{0}/xp4_usp_smsw_model_core_top.v"' -f $Imp213),
    ('"{0}/pcie_4_0_rp.v"' -f $Imp213),
    ('"{0}/sys_clk_gen.v"' -f $Imp213),
    ('"{0}/sys_clk_gen_ds.v"' -f $Imp213),
    ('"{0}/xilinx_pcie_uscale_rp.v"' -f $Imp213)
  )

  $rivetSv = @(
    "third_party/ref/tech_cells_generic/src/rtl/tc_sync.sv",
    "third_party/ref/tech_cells_generic/src/rtl/tc_clk.sv",
    "third_party/ref/common_cells/src/cc_rstgen_bypass.sv",
    "third_party/ref/common_cells/src/cc_rstgen.sv",
    "third_party/ref/common_cells/src/cc_cdc_2phase.sv",
    "third_party/ref/verilog-axis/rtl/axis_async_fifo.v",
    "third_party/ref/verilog-axis/rtl/axis_adapter.v",
    "rtl/pcie_ctrl/cdc/rivet_cdc_sync_bus.sv",
    "rtl/pcie_ctrl/cdc/rivet_cdc_axis.sv",
    "rtl/pcie_ctrl/cdc/rivet_cdc_cfg_mgmt.sv",
    "rtl/pcie_ctrl/rivet_pkg.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_mac_if.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_crc16.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_lcrc32.sv",
    "rtl/pcie_ctrl/dll/rivet_dllp_tx.sv",
    "rtl/pcie_ctrl/dll/rivet_dllp_rx.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_fc.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_sm.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_replay.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_tlp_tx.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_tlp_rx.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_tlp_tx16.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_tlp_rx16.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_tl_pack.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_tx_sf.sv",
    "rtl/pcie_ctrl/dll/rivet_dll_tl_unpack.sv",
    "rtl/pcie_ctrl/dll/rivet_dll.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_fc_stub.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_credit.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_tx_slice.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_tx_pack.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_fc_gate.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_cfg_space.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_cfg.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_rx_route.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_cq.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_cc.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_rq.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_rc.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_cq256.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_cc256.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_rq_wide.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_rc_wide.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_rq_g4.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_msi.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_aer.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_tx_mux.sv",
    "rtl/pcie_ctrl/tl/rivet_tl_pio_app.sv",
    "tb/bfm/pg213_ep/rtl/rivet_ep_dual_app.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_timer.sv",
    "rtl/pcie_ctrl/mac/rivet_ltssm.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_os_tx.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_os_rx.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_scrambler.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_descrambler.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_lane_map.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_eq.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_rx_deskew.sv",
    "rtl/pcie_ctrl/mac/rivet_mac_pipe_adapter.sv",
    "rtl/pcie_ctrl/mac/rivet_mac.sv",
    "rtl/pcie_ctrl/rivet_pcie_ctrl.sv",
    "rtl/phy/rivet_pipe_pg239_pad.sv",
    "tb/bfm/pg239_phy/rtl/rivet_pg239_ep.sv",
    "tb/bfm/pg213_ep/rtl/rivet_pg213_ep_swap.sv",
    "tb/bfm/pg213_ep/rtl/rivet_pg213_board.sv"
  ) | ForEach-Object { ('"{0}/{1}"' -f $RepoUnix, $_) }

  $glblSrc = Join-Path $Ex239 "sim\questa\glbl.v"
  if (-not (Test-Path $glblSrc)) {
    $glblSrc = Join-Path $Ex213 "sim\questa\glbl.v"
  }
  Require-Path $glblSrc "Missing glbl.v"
  Copy-Item -Force $glblSrc (Join-Path $WorkDir "glbl.v")

  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine("vlib questa_lib")
  [void]$sb.AppendLine("vlib questa_lib/work")
  [void]$sb.AppendLine("vlib questa_lib/msim")
  [void]$sb.AppendLine("vlib questa_lib/msim/gtwizard_ultrascale_v1_7_19")
  [void]$sb.AppendLine("vlib questa_lib/msim/xil_defaultlib")
  [void]$sb.AppendLine("vmap gtwizard_ultrascale_v1_7_19 questa_lib/msim/gtwizard_ultrascale_v1_7_19")
  [void]$sb.AppendLine("vmap xil_defaultlib questa_lib/msim/xil_defaultlib")
  [void]$sb.AppendLine("")
  [void]$sb.AppendLine(('vlog -work gtwizard_ultrascale_v1_7_19 -incr -mfcu "+incdir+{0}" \' -f $Imp239))
  for ($i = 0; $i -lt $gtStatic.Count; $i++) {
    $suffix = if ($i -lt $gtStatic.Count - 1) { " \" } else { "" }
    [void]$sb.AppendLine("$($gtStatic[$i])$suffix")
  }
  [void]$sb.AppendLine("")
  # PG239 PHY
  [void]$sb.AppendLine(('vlog -work xil_defaultlib -incr -mfcu "+incdir+{0}" \' -f $Imp239))
  for ($i = 0; $i -lt $phyCore.Count; $i++) {
    $suffix = if ($i -lt $phyCore.Count - 1) { " \" } else { "" }
    [void]$sb.AppendLine("$($phyCore[$i])$suffix")
  }
  [void]$sb.AppendLine("")
  # PG213 RP model (+ board_common macros via -mfcu prelude)
  # tb/bfm/pg213_ep/rtl comes first on +incdir so its tests.vh (the example's
  # tests plus rivet_pio_classes_test0, which simulate_rivet.do selects) wins.
  [void]$sb.AppendLine(('vlog -work xil_defaultlib -incr -mfcu "+incdir+{0}/tb/bfm/pg213_ep/rtl" "+incdir+{1}" "+define+RIVET_BFM_CLASSES" \' -f $RepoUnix, $Imp213))
  for ($i = 0; $i -lt $rpFiles.Count; $i++) {
    $suffix = if ($i -lt $rpFiles.Count - 1) { " \" } else { "" }
    [void]$sb.AppendLine("$($rpFiles[$i])$suffix")
  }
  [void]$sb.AppendLine("")
  [void]$sb.AppendLine("vlog -work xil_defaultlib \")
  [void]$sb.AppendLine(('"{0}/glbl.v"' -f $WorkUnix))
  [void]$sb.AppendLine("")
  $revDef = $(if ($Reverse) { "+RIVET_BFM_LANE_REVERSE" } else { "" })
  if ($Gen -ne 2) { $revDef += "+RIVET_BFM_GEN$Gen" }
  # Header sits next to rivet_pkg.sv. vlog's cwd is tb/bfm/pg213_ep/work, so the
  # package directory is on +incdir as well as the including-file directory.
  # With +acc=npr Questa keeps the default value of a connected net port as a
  # second driver. Variable ports have no such driver.
  [void]$sb.AppendLine(('vlog -work xil_defaultlib -sv -svinputport=var -incr -mfcu "+incdir+{0}" "+incdir+{1}/rtl/pcie_ctrl" "+incdir+{1}/third_party/ref/common_cells/include" "+define+RIVET_BFM_LANES={2}{3}" \' -f $Imp213, $RepoUnix, $Lanes, $revDef))
  for ($i = 0; $i -lt $rivetSv.Count; $i++) {
    $suffix = if ($i -lt $rivetSv.Count - 1) { " \" } else { "" }
    [void]$sb.AppendLine("$($rivetSv[$i])$suffix")
  }

  Set-Content -Path (Join-Path $WorkDir "compile.do") -Value $sb.ToString() -Encoding ASCII
}

Copy-Item -Force (Join-Path $BfmRoot "questa\elaborate_rivet.do") (Join-Path $WorkDir "elaborate.do")
if ($FullEq) {
  $el = Join-Path $WorkDir "elaborate.do"
  $g  = "vopt -G/board/RP/pcie_4_0_rport/pcie_4_0_int_inst/PL_EQ_BYPASS_PHASE23=2'b00 "
  (Get-Content $el -Raw).Replace("vopt ", $g) | Set-Content -Path $el -Encoding ASCII
}
Copy-Item -Force (Join-Path $BfmRoot "questa\simulate_rivet.do") (Join-Path $WorkDir "simulate.do")

if ($Step -eq "all" -or $Step -eq "compile") {
  Write-Host ""
  Write-Host "=== compile (rivet) ==="
  if (Test-Path (Join-Path $WorkDir "questa_lib")) {
    Remove-Item -Recurse -Force (Join-Path $WorkDir "questa_lib")
  }
  Copy-Item -Force (Join-Path $SimLib "modelsim.ini") (Join-Path $WorkDir "modelsim.ini")
  New-RivetCompileDo
  Push-Location $WorkDir
  try {
    Invoke-VsimDo "compile.do" "compile.log"
    if (Select-String -Path "compile.log" -Pattern "\*\* Error:" -Quiet) {
      Fail "compile failed - see $WorkDir\compile.log"
    }
  }
  finally { Pop-Location }
}

if ($Step -eq "all" -or $Step -eq "elaborate") {
  Write-Host ""
  Write-Host "=== elaborate (rivet) ==="
  Push-Location $WorkDir
  try {
    Invoke-VsimDo "elaborate.do" "elaborate.log"
    if ($LASTEXITCODE -ne 0) { Fail "elaborate failed - see $WorkDir\elaborate.log" }
    if (Select-String -Path "elaborate.log" -Pattern "\*\* Error:" -Quiet) {
      Fail "elaborate failed - see $WorkDir\elaborate.log"
    }
  }
  finally { Pop-Location }
}

if ($Step -eq "all" -or $Step -eq "simulate") {
  Write-Host ""
  Write-Host "=== simulate (rivet) ==="
  Push-Location $WorkDir
  try {
    if ($Gui) {
      & vsim -do "do {simulate.do}"
    } else {
      Invoke-VsimDo "simulate.do" "simulate.log"
      if ($LASTEXITCODE -ne 0) { Fail "simulate failed - see $WorkDir\simulate.log" }
    }
  }
  finally { Pop-Location }

  $log = Join-Path $WorkDir "simulate.log"
  if ((Test-Path $log) -and -not $Gui) {
    $text = Get-Content $log -Raw
    # A Xilinx test-app timeout or any failed class fails the run, even when
    # earlier classes passed.
    if ($text -match "TIMEOUT ERROR|SPEED FAIL|Class [A-E] FAIL") {
      Write-Host ""
      Write-Host "FAIL: PG213 RP + Rivet EP - timeout or failed class, see $log"
      exit 1
    }
    # The Root Port test program checks the data it reads back. TEST FAIL in
    # capitals is the example's system check against its own endpoint's IDs,
    # which Rivet does not share, so the match is case-sensitive.
    if ($text -cmatch "Test FAIL ---|Test FAILED ---|Rivet FAIL|FAIL - Test FAILED|TIMEOUT WARNING") {
      Write-Host ""
      Write-Host "FAIL: Root Port data check, see $log"
      exit 1
    }
    if ($text -match "Class E FAIL") {
      Write-Host ""
      Write-Host "FAIL: MemWr/MemRd app score - see $log"
      exit 1
    }
    if ($text -match "Class A\+C\+E|Class A\+C|Class A PASS|PG213 RP \+ Rivet EP PIO 1DW") {
      Write-Host ""
      if (-not ($text -cmatch "PASS - Test Completed Successfully")) {
        Write-Host "FAIL: the Root Port test program did not finish, see $log"
        exit 1
      }
      if ($text -match "Class E PASS") {
        Write-Host "PASS: PG213 RP + Rivet EP Class A+C+E (Gen$Gen x$Lanes $RevTag)"
      } elseif ($text -match "Class C PASS") {
        Write-Host "PASS: PG213 RP + Rivet EP Class A+C (Gen$Gen x$Lanes)"
      } else {
        Write-Host "PASS: PG213 RP + Rivet EP PIO 1DW (Gen$Gen x$Lanes)"
      }
      exit 0
    }
    if ($text -match "Class A FAIL|PIO 1DW incomplete") {
      Write-Host ""
      Write-Host "FAIL: Class A / PIO incomplete - see $log"
      exit 1
    }
    if ($text -match "Cfg Vendor/Device incomplete") {
      Write-Host ""
      Write-Host "FAIL: Cfg incomplete - see $log"
      exit 1
    }
    if ($text -match "Detect/Polling cycle|Config reached then back to Detect|link training timeout|TIMEOUT") {
      Write-Host ""
      Write-Host "FAIL: link training - see $log"
      exit 1
    }
    Write-Warning "No clear PASS/FAIL token in simulate.log - inspect $log"
    exit 2
  }
}

Write-Host ""
Write-Host "Done (step=$Step dut=$Dut)."

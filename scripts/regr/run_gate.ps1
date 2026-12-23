# Board-level netlist simulation for Rivet.
# PG213 RP BFM <-> VCU118 funcsim EP (mixed mode: behavioral PG239 + GTY,
# fabric from the post-route functional netlist, no SDF).
# Counterpart of run_regr.ps1 (UVM RTL regression). build/ is gitignored.
#
# Prereq (Vivado synth + impl-to-route + export; rerun after RTL changes):
#   fpga\vcu118\export_funcsim.cmd
#   -> fpga/vcu118/build/bfm_funcsim/sim/rivet_vcu118_ep_bfm_funcsim.v
#
# Usage (from anywhere; the script cds to the repo root):
#   powershell -ExecutionPolicy Bypass -File run_gate.ps1                  # compile+elaborate+simulate
#   powershell -ExecutionPolicy Bypass -File run_gate.ps1 -Step compile
#   powershell -ExecutionPolicy Bypass -File run_gate.ps1 -Step elaborate
#   powershell -ExecutionPolicy Bypass -File run_gate.ps1 -Step simulate
#   powershell -ExecutionPolicy Bypass -File run_gate.ps1 -Force           # recompile work lib
#   powershell -ExecutionPolicy Bypass -File run_gate.ps1 -TimeoutSec 7200 # per-step watchdog
#   powershell -ExecutionPolicy Bypass -File run_gate.ps1 -Rtl             # same board, top from RTL
#
# -Rtl compiles rivet_vcu118_ep_bfm and everything under it from source
# (with RIVET_PG239_SIM, so rivet_pcie_phy_wrap uses the PG239 model, not its stub)
# (work dir tb/bfm/pg213_ep/work_rtlboard, logs rtlboard_*.log) instead of
# the netlist. It needs no Vivado build, and it runs the top's simulation-only
# checks (the reset-order check in rivet_vcu118_ep), which synthesis removes.
#
# Work library: tb/bfm/pg213_ep/work_gate (kept apart from the RTL BFM
# flow's work/). Sources: PG213 RP model + behavioral PG239 + funcsim
# netlist + tb/bfm/pg213_ep/rtl/rivet_pg213_board_impl.sv (module board).
# No Rivet RTL — the netlist replaces it.

param(
  [ValidateSet("all", "compile", "elaborate", "simulate")]
  [string]$Step = "all",
  [switch]$Force,
  [switch]$Rtl,
  [int]$TimeoutSec = 7200
)

$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $Root

$Local = Join-Path $Root "scripts\local_paths.ps1"
if (Test-Path $Local) { . $Local }

$Out = Join-Path $Root "build\questa_regr"
New-Item -ItemType Directory -Force -Path $Out | Out-Null

# Example/simlib fallbacks — same logic as scripts/sim_bfm_pg213.ps1.
if (-not $env:RIVET_PG213_EX) {
  $env:RIVET_PG213_EX = Join-Path $Root "third_party\xilinx_ip\pcie4_uscale_plus_0_ex"
}
if (-not $env:RIVET_PG239_EX) {
  $env:RIVET_PG239_EX = Join-Path $Root "third_party\xilinx_ip\pcie_phy_0_ex"
}
if (-not $env:RIVET_QUESTA_SIMLIB) {
  $shared = if ($env:RIVET_PG239_EX_SRC) { Join-Path $env:RIVET_PG239_EX_SRC "pcie_phy_0_ex.cache\compile_simlib\questa" } else { "" }
  $local  = Join-Path $env:RIVET_PG213_EX "pcie4_uscale_plus_0_ex.cache\compile_simlib\questa"
  if ($shared -and (Test-Path (Join-Path $shared "modelsim.ini"))) {
    $env:RIVET_QUESTA_SIMLIB = $shared
  } else {
    $env:RIVET_QUESTA_SIMLIB = $local
  }
}

$Ex213    = $env:RIVET_PG213_EX
$Ex239    = $env:RIVET_PG239_EX
$SimLib   = $env:RIVET_QUESTA_SIMLIB
$BfmRoot  = Join-Path $Root "tb\bfm\pg213_ep"
$WorkDir  = Join-Path $BfmRoot $(if ($Rtl) { "work_rtlboard" } else { "work_gate" })
$Pfx      = $(if ($Rtl) { "rtlboard" } else { "gate" })
$LibDir   = Join-Path $WorkDir "questa_lib\msim\xil_defaultlib"
$Netlist  = Join-Path $Root "fpga\vcu118\build\bfm_funcsim\sim\rivet_vcu118_ep_bfm_funcsim.v"
# Checked copy of the netlist (see New-GateNetlist).
$GateNetlist = Join-Path $Root "fpga\vcu118\build\bfm_funcsim\sim\rivet_vcu118_ep_bfm_funcsim.gate.v"
$BoardSv  = Join-Path $BfmRoot "rtl\rivet_pg213_board_impl.sv"
$Summary  = Join-Path $Out "${Pfx}_summary.txt"

function Write-Result([string]$Msg) { Write-Host ("[$Pfx] " + $Msg) }
function Fail([string]$Msg) { Write-Result "FAIL $Msg"; exit 1 }
function Require-Path([string]$Path, [string]$Hint) {
  if (-not (Test-Path $Path)) { Fail ("Missing: {0}`n{1}" -f $Path, $Hint) }
}

$Vsim = (Get-Command vsim -ErrorAction SilentlyContinue).Source
if (-not $Vsim) { Fail "vsim missing (check scripts/local_paths.ps1)" }

Require-Path (Join-Path $Ex213 "imports\board.v") "Set RIVET_PG213_EX in scripts/local_paths.ps1"
Require-Path (Join-Path $Ex239 "imports\sys_clk_gen_ds.v") "Set RIVET_PG239_EX in scripts/local_paths.ps1"
Require-Path (Join-Path $SimLib "modelsim.ini") "compile_simlib missing. Run .\scripts\compile_simlib_pg239.ps1"
Require-Path $BoardSv "Missing gate board rivet_pg213_board_impl.sv"
if (-not $Rtl) {
  Require-Path $Netlist "Run fpga\vcu118\export_funcsim.cmd first (Vivado synth+impl+export)"
}

$Ex213Unix = ((Resolve-Path $Ex213).Path -replace '\\', '/')
$Ex239Unix = ((Resolve-Path $Ex239).Path -replace '\\', '/')
$RepoUnix  = ($Root -replace '\\', '/')
$WorkUnix  = ($WorkDir -replace '\\', '/')
$Imp213    = "$Ex213Unix/imports"
$Imp239    = "$Ex239Unix/imports"

# ----------------------------------------------------------- netlist check ---
# The funcsim dump black-boxes pcie_phy_0 and this flow drops in the behavioral
# PG239 model, so the PHY pins must keep their RTL meaning. If opt_design
# optimizes across that boundary it pushes inverters into the IP netlist
# (phy_rst_n and phy_phystatus_rst flip polarity) and adds a synthesized
# `lopt` pin; the model then sits in reset forever. vcu118_bfm_funcsim.xdc
# sets DONT_TOUCH on the PHY cell to stop that. A `lopt` pin on the PHY
# instance means the constraint did not take: refuse the netlist.
function New-GateNetlist {
  $lines = Get-Content $Netlist
  $inPhy = $false
  $lopt = 0
  foreach ($line in $lines) {
    if (-not $inPhy -and $line -match '^\s*pcie_phy_0\s+\S+') { $inPhy = $true; continue }
    if ($inPhy) {
      if ($line -match '^\s*\.lopt\(') { $lopt++ }
      if ($line -match '\)\);?\s*$') { $inPhy = $false }
    }
  }
  if ($lopt -ne 0) {
    Fail ("pcie_phy_0 has a synthesized lopt pin: its boundary was optimized and " +
          "the behavioral PHY would not match. Rebuild with DONT_TOUCH on the PHY " +
          "(fpga/vcu118/constraints/vcu118_bfm_funcsim.xdc).")
  }
  Set-Content -Path $GateNetlist -Value $lines -Encoding ASCII
  Write-Result "netlist checked: pcie_phy_0 boundary intact"
}

# Source list of the VCU118 BFM top (-Rtl), relative to the repository root:
# the controller file lists, then the board-level RTL in dependency order.
function Get-RtlBoardFiles {
  function Expand-FileList([string]$List) {
    foreach ($line in Get-Content (Join-Path $Root $List)) {
      $t = $line.Trim()
      if ($t -eq "" -or $t.StartsWith("#")) { continue }
      if ($t.StartsWith("-f ")) { Expand-FileList $t.Substring(3).Trim(); continue }
      $t
    }
  }
  @(Expand-FileList "rtl/filelist_core.f") + @(
    "rtl/phy/rivet_pipe_pg239_pad.sv",
    "rtl/phy/rivet_pcie_phy_wrap.sv",
    "fpga/common/rivet_fpga_pio256.sv",
    "fpga/common/rivet_dbg_regs.sv",
    "fpga/common/rivet_ltssm_dwell.sv",
    "fpga/vcu118/rtl/rivet_vcu118_ep.sv",
    "fpga/vcu118/rtl/rivet_vcu118_ep_bfm.sv"
  )
}

# ------------------------------------------------------------- compile.do ---
function New-GateCompileDo {
  # GT static + PG239 behavioral + PG213 RP lists are identical to the RTL
  # BFM flow (scripts/sim_bfm_pg213.ps1); only the Rivet RTL group is
  # replaced by the funcsim netlist + gate board.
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

  # The netlist is plain Verilog (write_verilog -mode funcsim); the gate
  # board is SystemVerilog ($sformatf/string). One -sv invocation covers both.
  $gateSv = @(
    ('"{0}/fpga/vcu118/build/bfm_funcsim/sim/rivet_vcu118_ep_bfm_funcsim.gate.v"' -f $RepoUnix),
    ('"{0}/tb/bfm/pg213_ep/rtl/rivet_pg213_board_impl.sv"' -f $RepoUnix)
  )
  if ($Rtl) {
    $gateSv = @(Get-RtlBoardFiles | ForEach-Object { ('"{0}/{1}"' -f $RepoUnix, $_) }) +
               @(('"{0}/tb/bfm/pg213_ep/rtl/rivet_pg213_board_impl.sv"' -f $RepoUnix))
  }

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
  # PG239 PHY behavioral (pcie_phy_0 was stripped from the netlist).
  [void]$sb.AppendLine(('vlog -work xil_defaultlib -incr -mfcu "+incdir+{0}" \' -f $Imp239))
  for ($i = 0; $i -lt $phyCore.Count; $i++) {
    $suffix = if ($i -lt $phyCore.Count - 1) { " \" } else { "" }
    [void]$sb.AppendLine("$($phyCore[$i])$suffix")
  }
  [void]$sb.AppendLine("")
  # PG213 RP model (+ board_common macros via -mfcu prelude). The repo's
  # tb/bfm/pg213_ep/rtl comes first on +incdir so its tests.vh (example tests
  # plus rivet_board_test0) shadows the example's.
  [void]$sb.AppendLine(('vlog -work xil_defaultlib -incr -mfcu "+incdir+{0}/tb/bfm/pg213_ep/rtl" "+incdir+{1}" \' -f $RepoUnix, $Imp213))
  for ($i = 0; $i -lt $rpFiles.Count; $i++) {
    $suffix = if ($i -lt $rpFiles.Count - 1) { " \" } else { "" }
    [void]$sb.AppendLine("$($rpFiles[$i])$suffix")
  }
  [void]$sb.AppendLine("")
  [void]$sb.AppendLine("vlog -work xil_defaultlib \")
  [void]$sb.AppendLine(('"{0}/glbl.v"' -f $WorkUnix))
  [void]$sb.AppendLine("")
  # Fabric netlist + gate board. No Rivet RTL, no +define+RIVET_BFM_* —
  # rivet_pg213_board_impl.sv hardcodes x4 forward.
  if ($Rtl) {
    # With +acc=npr Questa keeps the default value of a connected net port as a
    # second driver. Variable ports have no such driver.
    [void]$sb.AppendLine(('vlog -work xil_defaultlib -sv -svinputport=var -incr -mfcu -timescale 1ps/1ps +define+RIVET_PG239_SIM "+incdir+{0}/rtl/pcie_ctrl" "+incdir+{0}/third_party/ref/common_cells/include" \' -f $RepoUnix))
  } else {
    [void]$sb.AppendLine("vlog -work xil_defaultlib -sv -incr -mfcu \")
  }
  for ($i = 0; $i -lt $gateSv.Count; $i++) {
    $suffix = if ($i -lt $gateSv.Count - 1) { " \" } else { "" }
    [void]$sb.AppendLine("$($gateSv[$i])$suffix")
  }

  Set-Content -Path (Join-Path $WorkDir "compile.do") -Value $sb.ToString() -Encoding ASCII
}

function New-GateSimulateDo {
  # simulate_rivet.do + -suppress 7061 (netlist has no `timescale`).
  $do = @"
# Gate-level: PG213 RP + VCU118 funcsim EP (board_opt).
onbreak {quit -f}
onerror {quit -f}

vmap xil_defaultlib questa_lib/msim/xil_defaultlib
vmap gtwizard_ultrascale_v1_7_19 questa_lib/msim/gtwizard_ultrascale_v1_7_19

vsim -c -suppress 7061 -lib xil_defaultlib board_opt +TESTNAME=rivet_board_test0

set NumericStdNoWarnings 1
set StdArithNoWarnings 1

run -all
quit -force
"@
  Set-Content -Path (Join-Path $WorkDir "simulate.do") -Value $do -Encoding ASCII
}

# --------------------------------------------------------------- runner -----
function Invoke-Do([string]$DoFile, [string]$LogFile) {
  if (Test-Path $LogFile) { Remove-Item $LogFile -Force }
  $errLog = "$LogFile.err"
  if (Test-Path $errLog) { Remove-Item $errLog -Force }

  $script:TimedOut = $false
  # Start-Process does NOT inherit Push-Location's location in PS 5.1 — it
  # starts in the process's original cwd — so -WorkingDirectory is required.
  # It also joins ArgumentList with spaces and does no escaping, so the -do
  # script keeps its own double quotes. onerror guarantees vsim exits even
  # when the do file aborts mid-way.
  # NOTE: parenthesize the concatenation — inside @(), the comma binds tighter
  # than +, so without parens the array splits into 5 elements and the join
  # injects spaces around the do-file name ("do { compile.do }").
  $proc = Start-Process -FilePath $Vsim `
    -ArgumentList @("-c", "-do", ('"onerror {quit -f}; do {' + $DoFile + '}; quit -f"')) `
    -WorkingDirectory $WorkDir -NoNewWindow -PassThru `
    -RedirectStandardOutput $LogFile -RedirectStandardError $errLog
  $script:TimedOut = -not $proc.WaitForExit($TimeoutSec * 1000)
  if ($script:TimedOut) {
    try { $proc.Kill() } catch { }
    try { $proc.WaitForExit(5000) } catch { }
  }

  if ((Test-Path $errLog) -and ((Get-Item $errLog).Length -gt 0)) {
    Add-Content -Path $LogFile -Value "--- stderr ---" -Encoding ascii
    Get-Content $errLog | Add-Content -Path $LogFile -Encoding ascii
  }
}

function Get-LogText([string]$LogFile) {
  return (Get-Content -Path $LogFile -Raw -ErrorAction SilentlyContinue)
}

# --- compile -----------------------------------------------------------------
if ($Step -eq "all" -or $Step -eq "compile") {
  $testsVh = Join-Path $BfmRoot "rtl\tests.vh"
  $fp = "GATECHECK=2 NETLIST={0}/{1} BOARD={2}/{3} TESTS={4}/{5}" -f `
    (Get-Item $Netlist).LastWriteTimeUtc.Ticks, (Get-Item $Netlist).Length,
    (Get-Item $BoardSv).LastWriteTimeUtc.Ticks, (Get-Item $BoardSv).Length,
    (Get-Item $testsVh).LastWriteTimeUtc.Ticks, (Get-Item $testsVh).Length
  if ($Rtl) { $fp = "RTL " + (Get-Date -Format o) }   # sources change often: always compile
  $fpFile = Join-Path $WorkDir "defines.txt"
  $libOk = Test-Path (Join-Path $LibDir "_info")
  if (-not $Force -and $libOk -and (Test-Path $fpFile) -and
      ((Get-Content $fpFile -Raw) -replace "`r|`n", "").Trim() -eq $fp) {
    Write-Result "COMPILE REUSE (netlist + board unchanged)"
  } else {
    Write-Result "=== compile ($Pfx) ==="
    if (Test-Path (Join-Path $WorkDir "questa_lib")) {
      Remove-Item -Recurse -Force (Join-Path $WorkDir "questa_lib")
    }
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    Copy-Item -Force (Join-Path $SimLib "modelsim.ini") (Join-Path $WorkDir "modelsim.ini")
    if (-not $Rtl) { New-GateNetlist }
    New-GateCompileDo
    $log = Join-Path $Out "${Pfx}_compile.log"
    Invoke-Do "compile.do" $log
    $text = Get-LogText $log
    if ($script:TimedOut) { Fail "compile timeout (${TimeoutSec}s) - see $log" }
    if (-not $text -or $text -match "\*\* Error:|Cannot open macro file") { Fail "compile failed - see $log" }
    if (-not (Test-Path (Join-Path $LibDir "_info"))) { Fail "compile produced no library - see $log" }
    Set-Content -Path $fpFile -Value $fp -Encoding ascii
    Write-Result "COMPILE PASS"
  }
}

# --- elaborate ---------------------------------------------------------------
if ($Step -eq "all" -or $Step -eq "elaborate") {
  Write-Result "=== elaborate ($Pfx) ==="
  Copy-Item -Force (Join-Path $BfmRoot "questa\elaborate_rivet.do") (Join-Path $WorkDir "elaborate.do")
  $log = Join-Path $Out "${Pfx}_elaborate.log"
  Invoke-Do "elaborate.do" $log
  $text = Get-LogText $log
  if ($script:TimedOut) { Fail "elaborate timeout (${TimeoutSec}s) - see $log" }
  if (-not $text -or $text -match "\*\* Error:|Cannot open macro file") { Fail "elaborate failed - see $log" }
  if (-not (Test-Path (Join-Path $LibDir "board_opt"))) { Fail "board_opt missing - see $log" }
  Write-Result "ELABORATE PASS"
}

# --- simulate ----------------------------------------------------------------
if ($Step -eq "all" -or $Step -eq "simulate") {
  Write-Result "=== simulate ($Pfx) ==="
  New-GateSimulateDo
  $log = Join-Path $Out "${Pfx}_simulate.log"
  Invoke-Do "simulate.do" $log
  $text = Get-LogText $log
  $wall = ""
  $mWall = [regex]::Matches($text, "CPU Time:\s*([\d.]+)\s*s")
  if ($mWall.Count -gt 0) { $wall = $mWall[$mWall.Count - 1].Groups[1].Value }

  $status = "UNKNOWN"
  $reason = "no PASS/FAIL token in $log"
  if ($script:TimedOut) {
    $status = "TIMEOUT"; $reason = "wall clock > ${TimeoutSec}s"
  } elseif (-not $text) {
    $status = "NORUN"; $reason = "empty log - vsim never ran"
  } elseif ($text -match "Rivet FAIL|FAIL - Test FAILED") {
    $status = "FAIL"; $reason = "rivet_board_test0 check failed"
  } elseif ($text -match "(?m)^# \*\* Error") {
    # An assertion or a simulator error, even if the test itself completed.
    $status = "FAIL"; $reason = "vsim error - see $log"
  } elseif (($text -match "Class A PASS") -and ($text -match "Rivet PASS --- debug ID") -and
            ($text -match "Rivet PASS --- LINK") -and
            ($text -match "PASS - Test Completed Successfully")) {
    $status = "PASS"; $reason = "Gen2 link, Class A, BAR0 readback, debug ID"
  } elseif ($text -match "Class A FAIL|Cfg Vendor/Device incomplete") {
    $status = "FAIL"; $reason = "Class A / Cfg incomplete"
  } elseif ($text -match "link training timeout|Config reached then back to Detect|TIMEOUT") {
    $status = "FAIL"; $reason = "link training"
  }

  $line = "{0} wall={1}s reason={2} log={3}" -f $status, $wall, $reason, $log
  Set-Content -Path $Summary -Value $line -Encoding ascii
  Write-Result $line
  if ($status -eq "PASS") { exit 0 }
  if ($status -eq "UNKNOWN") { exit 2 }
  exit 1
}

Write-Result "Done (step=$Step)."
exit 0

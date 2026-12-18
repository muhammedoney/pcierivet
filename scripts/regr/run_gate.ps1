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
#
# Work library: tb/bfm/pg213_ep/work_gate (kept apart from the RTL BFM
# flow's work/). Sources: PG213 RP model + behavioral PG239 + funcsim
# netlist + tb/bfm/pg213_ep/rtl/rivet_pg213_board_impl.sv (module board).
# No Rivet RTL — the netlist replaces it.

param(
  [ValidateSet("all", "compile", "elaborate", "simulate")]
  [string]$Step = "all",
  [switch]$Force,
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
$WorkDir  = Join-Path $BfmRoot "work_gate"
$LibDir   = Join-Path $WorkDir "questa_lib\msim\xil_defaultlib"
$Netlist  = Join-Path $Root "fpga\vcu118\build\bfm_funcsim\sim\rivet_vcu118_ep_bfm_funcsim.v"
# Patched copy (see New-GateNetlist): the funcsim dump connects a synthesized
# .lopt port on pcie_phy_0 that the behavioral PG239 model does not have.
$GateNetlist = Join-Path $Root "fpga\vcu118\build\bfm_funcsim\sim\rivet_vcu118_ep_bfm_funcsim.gate.v"
$BoardSv  = Join-Path $BfmRoot "rtl\rivet_pg213_board_impl.sv"
$Summary  = Join-Path $Out "gate_summary.txt"

function Write-Result([string]$Msg) { Write-Host ("[gate] " + $Msg) }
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
Require-Path $Netlist "Run fpga\vcu118\export_funcsim.cmd first (Vivado synth+impl+export)"

$Ex213Unix = ((Resolve-Path $Ex213).Path -replace '\\', '/')
$Ex239Unix = ((Resolve-Path $Ex239).Path -replace '\\', '/')
$RepoUnix  = ($Root -replace '\\', '/')
$WorkUnix  = ($WorkDir -replace '\\', '/')
$Imp213    = "$Ex213Unix/imports"
$Imp239    = "$Ex239Unix/imports"

# ------------------------------------------------------------- netlist fix ---
# write_verilog -mode funcsim emits synthesized `lopt` ports (Vivado's
# replicated high-fanout register nets). The stripped pcie_phy_0 module is
# replaced by the behavioral PG239 model, which has no lopt port -> vopt-2912.
#
# In this design the whole lopt chain ends at exactly one load: the top-level
# OBUF for led[1] (phy_ready). Vivado's output SWEEP replaced the original
# ep.led[1] net with the lopt chain, so by function-preserving optimization
# lopt == rivet_pcie_phy_wrap.phy_ready. Patch the netlist accordingly:
#   1. drop .lopt(...) from the pcie_phy_0 instance (port does not exist)
#   2. drive the wrap's lopt wire from phy_ready instead
function New-GateNetlist {
  $lines = Get-Content $Netlist
  $out = New-Object System.Collections.Generic.List[string]
  $inPhy = $false
  $inWrap = $false
  $loptDropped = 0
  $assignAdded = 0

  foreach ($line in $lines) {
    if ($line -match '^\s*module\s+rivet_pcie_phy_wrap\b') { $inWrap = $true }
    elseif ($inWrap -and $line -match '^\s*endmodule') { $inWrap = $false }

    if (-not $inPhy -and $line -match '^\s*pcie_phy_0\s+\S+\s*$') {
      $inPhy = $true
      $out.Add($line)
      continue
    }
    if ($inPhy) {
      if ($line -match '^\s*\.lopt\([^)]*\),?\s*$') {
        $loptDropped++
        # If lopt was the LAST port the previous line keeps a dangling comma.
        if ($line -match '\)\);?\s*$' -and $out.Count -gt 0) {
          $prev = $out[$out.Count - 1]
          $out[$out.Count - 1] = $prev -replace ',\s*$', ''
        }
        if ($line -match '\)\);?\s*$') { $inPhy = $false }
        continue
      }
      if ($line -match '\)\);?\s*$') { $inPhy = $false }
      $out.Add($line)
      continue
    }

    $out.Add($line)
    if ($inWrap -and $assignAdded -eq 0 -and $line -match '^\s*assign\s+phy_ready\s*=') {
      $out.Add("  assign lopt = phy_ready;")
      $assignAdded++
    }
  }

  if ($loptDropped -ne 1 -or $assignAdded -ne 1) {
    Fail (("netlist patch failed (loptDropped={0} assignAdded={1}, expected 1/1) - " +
           "funcsim layout changed, update New-GateNetlist") -f $loptDropped, $assignAdded)
  }
  Set-Content -Path $GateNetlist -Value $out -Encoding ASCII
  Write-Result ("netlist patched: dropped {0} pcie_phy_0 .lopt conn, added assign lopt = phy_ready" -f $loptDropped)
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
  # PG213 RP model (+ board_common macros via -mfcu prelude)
  [void]$sb.AppendLine(('vlog -work xil_defaultlib -incr -mfcu "+incdir+{0}" \' -f $Imp213))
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
  [void]$sb.AppendLine("vlog -work xil_defaultlib -sv -incr -mfcu \")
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

vsim -c -suppress 7061 -lib xil_defaultlib board_opt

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
  $fp = "GATEPATCH=1 NETLIST={0}/{1} BOARD={2}/{3}" -f `
    (Get-Item $Netlist).LastWriteTimeUtc.Ticks, (Get-Item $Netlist).Length,
    (Get-Item $BoardSv).LastWriteTimeUtc.Ticks, (Get-Item $BoardSv).Length
  $fpFile = Join-Path $WorkDir "defines.txt"
  $libOk = Test-Path (Join-Path $LibDir "_info")
  if (-not $Force -and $libOk -and (Test-Path $fpFile) -and
      ((Get-Content $fpFile -Raw) -replace "`r|`n", "").Trim() -eq $fp) {
    Write-Result "COMPILE REUSE (netlist + board unchanged)"
  } else {
    Write-Result "=== compile (gate) ==="
    if (Test-Path (Join-Path $WorkDir "questa_lib")) {
      Remove-Item -Recurse -Force (Join-Path $WorkDir "questa_lib")
    }
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    Copy-Item -Force (Join-Path $SimLib "modelsim.ini") (Join-Path $WorkDir "modelsim.ini")
    New-GateNetlist
    New-GateCompileDo
    $log = Join-Path $Out "gate_compile.log"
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
  Write-Result "=== elaborate (gate) ==="
  Copy-Item -Force (Join-Path $BfmRoot "questa\elaborate_rivet.do") (Join-Path $WorkDir "elaborate.do")
  $log = Join-Path $Out "gate_elaborate.log"
  Invoke-Do "elaborate.do" $log
  $text = Get-LogText $log
  if ($script:TimedOut) { Fail "elaborate timeout (${TimeoutSec}s) - see $log" }
  if (-not $text -or $text -match "\*\* Error:|Cannot open macro file") { Fail "elaborate failed - see $log" }
  if (-not (Test-Path (Join-Path $LibDir "board_opt"))) { Fail "board_opt missing - see $log" }
  Write-Result "ELABORATE PASS"
}

# --- simulate ----------------------------------------------------------------
if ($Step -eq "all" -or $Step -eq "simulate") {
  Write-Result "=== simulate (gate) ==="
  New-GateSimulateDo
  $log = Join-Path $Out "gate_simulate.log"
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
  } elseif ($text -match "Test Completed Successfully \(PG213 RP \+ VCU118 funcsim EP Class A\)") {
    $status = "PASS"; $reason = "Class A (Cfg + BAR0 PIO 1DW)"
  } elseif ($text -match "Class A FAIL|Cfg Vendor/Device incomplete") {
    $status = "FAIL"; $reason = "Class A / Cfg incomplete"
  } elseif ($text -match "link training timeout|Config reached then back to Detect|TIMEOUT") {
    $status = "FAIL"; $reason = "link training"
  } elseif ($text -match "\*\* Error") {
    $status = "FAIL"; $reason = "vsim error - see $log"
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

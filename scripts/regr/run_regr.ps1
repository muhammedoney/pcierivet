# Questa UVM regression runner for Rivet.
# Gen2 / Gen3 / Gen4 x EP / RC / USP / DSP, lanes x1 / x2 / x4.
# Outputs go to build/questa_regr/ (gitignored).
#
# Usage (from anywhere; the script cds to the repo root):
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1                 # all smoke tests
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1 -Gen 4          # one generation
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1 -Gen 3 -Mode 1  # RC at 8 GT/s
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1 -Test memwr     # substring filter
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1 -Group g3ep     # named group(s)
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1 -Perf           # add perf_* tests
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1 -List           # print the manifest
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1 -Force          # recompile every work lib
#   powershell -ExecutionPolicy Bypass -File run_regr.ps1 -Gate           # gate-level DUT
#
# -Gate replaces the RTL controller with a post-synthesis (not post-route)
# out-of-context netlist of rivet_pcie_ctrl (one OOC synthesis per GEN/LANES/MODE, synthesized on
# demand into gate_netlists/ and cached by an RTL fingerprint). Everything
# else — interfaces, UVM bench, PHY/other RTL — is the same as the RTL run.
# Gate results go to summary_gate.txt / results_gate.csv, gate work libs get
# a _gate suffix, and test logs get a _gate suffix, so RTL outputs stay
# untouched. vsim additionally links unisims_ver for the gate primitives.
#
# Each (GEN, LANES, MODE) elaboration gets its own work library, keyed by a
# defines.txt fingerprint, because RIVET_TB_GEN / RIVET_TB_MODE /
# RIVET_TB_PIPE_W / RIVET_RQ_* are all compile-time.

param(
  [int]$Gen = 0,          # 0 = all
  [int]$Lanes = 0,        # 0 = all
  [int]$Mode = -1,        # -1 = all (0=EP 1=RC 2=USP 3=DSP)
  [string]$Test = "",     # substring filter on the test name
  [string[]]$Group = @(), # group name filter, e.g. g3ep g4rc perf
  [switch]$Perf,          # include the perf_* tests (excluded by default)
  [switch]$List,          # print the manifest and exit
  [switch]$Force,         # recompile every work library
  [switch]$Gate,          # DUT = post-synthesis rivet_pcie_ctrl netlist
  [int]$TimeoutSec = 900  # per-test wall-clock watchdog
)

$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $Root

$Local = Join-Path $Root "scripts\local_paths.ps1"
if (Test-Path $Local) { . $Local }

$Out = Join-Path $Root "build\questa_regr"
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$Summary = Join-Path $Out "summary.txt"
$Csv = Join-Path $Out "results.csv"
if ($Gate) {
  # Keep RTL artifacts intact: gate runs get their own summary/CSV.
  $Summary = Join-Path $Out "summary_gate.txt"
  $Csv     = Join-Path $Out "results_gate.csv"
}

$Vsim = (Get-Command vsim -ErrorAction SilentlyContinue).Source
if (-not $Vsim) {
  Write-Output "COMPILE FAIL vsim missing (check scripts/local_paths.ps1)"
  exit 1
}

# ---------------------------------------------------------------- manifest ---
# Group names: g2ep g2x1 g2x2 g2rc g2usp g2dsp g3ep g3rc g3usp g3dsp
#              g4ep g4rc g4usp g4dsp perf
$Manifest = @()
function Add-Test([string]$Name, [int]$G, [int]$L, [int]$M, [string]$Grp, [string]$Tier, [int]$Seed = 0) {
  # Seed 0 keeps the simulator default. Other seeds run as <name>_s<seed>.
  $script:Manifest += [pscustomobject]@{
    Name = $Name; Gen = $G; Lanes = $L; Mode = $M; Group = $Grp; Tier = $Tier; Seed = $Seed
  }
}

# --- Gen2 EP (MODE=0, 16-bit PIPE) -----------------------------------------
foreach ($n in @(
    "smoke_dllp_fc_gen2_x4", "smoke_tlp_rq_memwr_gen2_x4", "smoke_tlp_cq_cc_gen2_x4",
    "smoke_tlp_rq_rc_gen2_x4", "smoke_tlp_cpl_unexp_gen2_x4", "smoke_tlp_cq_cc_mem64_gen2_x4", "smoke_cfg_mgmt_gen2_x4",
    "smoke_msi_gen2_x4", "smoke_msix_gen2_x4", "smoke_aer_gen2_x4",
    "smoke_companion_gen2_x4", "ltssm_l0_gen2_x4", "smoke_gen2_x4",
    "smoke_recovery_l0_gen2_x4", "smoke_recovery_ext_synch_gen2_x4", "smoke_recovery_ts_gen2_x4", "smoke_recovery_speed_gen2_x4",
    "smoke_recovery_downshift_gen2_x4", "smoke_aspm_l0s_gen2_x4",
    "smoke_aspm_l1_gen2_x4", "smoke_rxstatus_err_gen2_x4",
    "smoke_linkwidth_peer_x2_dut_x4", "smoke_linkwidth_peer_x1_dut_x4",
    "smoke_link_reversed_x4", "smoke_hot_reset_gen2_x4", "smoke_disabled_gen2_x4",
    "smoke_hot_reset_late_gen2_x4", "smoke_disabled_late_gen2_x4", "smoke_disabled_ei_exit_gen2_x4",
    "smoke_dl_lcrc_err_gen2_x4", "smoke_dl_end_pad_gen2_x4", "smoke_dl_nullify_gen2_x4", "smoke_err_msg_cor_gen2_x4", "smoke_malformed_len_gen2_x4", "smoke_dl_seq_dup_gen2_x4", "smoke_dl_nak_rx_gen2_x4",
    "smoke_dl_ack_lost_gen2_x4", "smoke_dl_retry_full_gen2_x4", "smoke_dl_replay_roll_gen2_x4", "smoke_dl_ack_stale_gen2_x4", "smoke_dl_nak_own_gen2_x4",
    "smoke_lane_skew_gen2_x4", "smoke_polarity_gen2_x4", "smoke_skp_eb_gen2_x4",
    "smoke_credit_starve_gen2_x4",
    "smoke_backpressure_gen2_x4",
    "smoke_perst_traffic_gen2_x4", "smoke_recovery_traffic_gen2_x4", "smoke_hot_reset_traffic_gen2_x4", "smoke_disabled_traffic_gen2_x4",
    "smoke_cfg_walk_gen2_x4", "smoke_cfg_early_gen2_x4", "smoke_ur_gen2_x4"
  )) { Add-Test $n 2 4 0 "g2ep" "smoke" }
foreach ($s in 1..5) { Add-Test "soak_mixed_gen2_x4" 2 4 0 "g2ep" "smoke" $s }

# --- Gen2 narrower lanes ----------------------------------------------------
foreach ($n in @(
    "smoke_dllp_fc_gen2_x1", "smoke_tlp_rq_memwr_gen2_x1", "smoke_cfg_mgmt_gen2_x1",
    "smoke_gen2_x1", "ltssm_l0_gen2_x1"
  )) { Add-Test $n 2 1 0 "g2x1" "smoke" }
foreach ($n in @(
    "smoke_tlp_rq_memwr_gen2_x2", "smoke_tlp_cq_cc_gen2_x2", "smoke_gen2_x2",
    "ltssm_l0_gen2_x2", "smoke_link_reversed_x2"
  )) { Add-Test $n 2 2 0 "g2x2" "smoke" }

# --- Gen2 port roles --------------------------------------------------------
foreach ($n in @(
    "smoke_cfg_type1_gen2_rc_x4", "smoke_cfg_ur_gen2_rc_x4", "smoke_rc_cfg_gen2_x4",
    "smoke_cfg_type0_req_gen2_rc_x4"
  )) { Add-Test $n 2 4 1 "g2rc" "smoke" }
Add-Test "ltssm_l0_gen2_usp_x4" 2 4 2 "g2usp" "smoke"
Add-Test "ltssm_l0_gen2_dsp_x4" 2 4 3 "g2dsp" "smoke"

# --- Gen3 EP (32-bit PIPE, RIVET_RQ_WIDE) -----------------------------------
foreach ($n in @(
    "smoke_gen3_l0_x4", "smoke_gen3_memwr_x4", "smoke_gen3_cpld_x4",
    "smoke_gen3_block_x4", "smoke_gen3_ts_x4",
    "smoke_hot_reset_gen3_x4", "smoke_disabled_gen3_x4", "smoke_dl_replay_gen3_x4",
    "smoke_eq_req_gen3_x4", "smoke_cq_cc_8dw_gen3_x4",
    "smoke_dl_replay_gen3_x4_at_x2", "smoke_dl_replay_gen3_x4_at_x1",
    "smoke_cq_cc_8dw_gen3_x4_at_x2", "smoke_cq_cc_8dw_gen3_x4_at_x1"
  )) { Add-Test $n 3 4 0 "g3ep" "smoke" }

# --- Gen3 port roles --------------------------------------------------------
foreach ($n in @(
    "smoke_gen3_cfg_rc_x4", "smoke_gen3_l0_rc_x4", "smoke_gen3_memwr_rc_x4",
    "smoke_gen3_cpld_rc_x4", "smoke_hot_reset_gen3_rc_x4",
    "smoke_disabled_gen3_rc_x4", "smoke_eq_req_gen3_rc_x4"
  )) { Add-Test $n 3 4 1 "g3rc" "smoke" }
foreach ($n in @("smoke_gen3_l0_usp_x4", "smoke_gen3_memwr_usp_x4", "smoke_gen3_cpld_usp_x4")) {
  Add-Test $n 3 4 2 "g3usp" "smoke"
}
foreach ($n in @("smoke_gen3_l0_dsp_x4", "smoke_gen3_memwr_dsp_x4", "smoke_gen3_cpld_dsp_x4")) {
  Add-Test $n 3 4 3 "g3dsp" "smoke"
}

# --- Gen4 EP (64-bit PIPE, RIVET_RQ_G4) -------------------------------------
foreach ($n in @(
    "smoke_gen4_l0_x4", "smoke_gen4_memwr_x4", "smoke_gen4_cpld_x4",
    "smoke_gen4_block_x4", "smoke_hot_reset_gen4_x4", "smoke_disabled_gen4_x4", "smoke_dl_replay_gen4_x4",
    "smoke_eq_req_gen4_x4", "smoke_cq_cc_8dw_gen4_x4"
  )) { Add-Test $n 4 4 0 "g4ep" "smoke" }

# --- Gen4 port roles --------------------------------------------------------
foreach ($n in @(
    "smoke_gen4_cfg_rc_x4", "smoke_gen4_l0_rc_x4", "smoke_gen4_memwr_rc_x4",
    "smoke_gen4_cpld_rc_x4", "smoke_hot_reset_gen4_rc_x4",
    "smoke_disabled_gen4_rc_x4", "smoke_eq_req_gen4_rc_x4"
  )) { Add-Test $n 4 4 1 "g4rc" "smoke" }
foreach ($n in @("smoke_gen4_l0_usp_x4", "smoke_gen4_memwr_usp_x4", "smoke_gen4_cpld_usp_x4")) {
  Add-Test $n 4 4 2 "g4usp" "smoke"
}
foreach ($n in @("smoke_gen4_l0_dsp_x4", "smoke_gen4_memwr_dsp_x4", "smoke_gen4_cpld_dsp_x4")) {
  Add-Test $n 4 4 3 "g4dsp" "smoke"
}

# --- Performance (opt-in with -Perf) ----------------------------------------
foreach ($n in @(
    "perf_rq_sweep_gen2_x4", "perf_rq_memwr64_gen2_x4", "perf_rq_memrd_gen2_x4",
    "perf_rq_memwr_gen2_x4", "perf_rq_rc_lat_gen2_x4", "perf_cq_cc_gen2_x4",
    "perf_credit_stall_gen2_x4"
  )) { Add-Test $n 2 4 0 "perf" "perf" }
foreach ($n in @("perf_rq_sweep_gen3_x4", "perf_rq_memwr64_gen3_x4", "perf_rq_memrd_gen3_x4")) {
  Add-Test $n 3 4 0 "perf" "perf"
}
foreach ($n in @("perf_rq_memwr64_gen4_x4", "perf_rq_memrd_gen4_x4")) {
  Add-Test $n 4 4 0 "perf" "perf"
}

# Tests that are allowed to fail (tracked, reported, but do not fail the run).
$KnownFail = @()

# ---------------------------------------------------------------- filtering --
$Filtered = @()
foreach ($t in $Manifest) {
  if ($t.Tier -eq "perf" -and -not $Perf) { continue }
  if ($Gen -ne 0 -and $t.Gen -ne $Gen) { continue }
  if ($Lanes -ne 0 -and $t.Lanes -ne $Lanes) { continue }
  if ($Mode -ge 0 -and $t.Mode -ne $Mode) { continue }
  if ($Group.Count -gt 0 -and ($Group -notcontains $t.Group)) { continue }
  if ($Test -ne "" -and ($t.Name -notlike "*$Test*")) { continue }
  $Filtered += $t
}

if ($List -or $Filtered.Count -eq 0) {
  Write-Output ("{0,-38} {1,4} {2,5} {3,5} {4,-7} {5}" -f "TEST", "GEN", "LANES", "MODE", "GROUP", "TIER")
  foreach ($t in $Filtered) {
    Write-Output ("{0,-38} {1,4} {2,5} {3,5} {4,-7} {5}" -f $t.Name, $t.Gen, $t.Lanes, $t.Mode, $t.Group, $t.Tier)
  }
  Write-Output ("{0} test(s) selected / {1} in manifest" -f $Filtered.Count, $Manifest.Count)
  if ($Filtered.Count -eq 0) { exit 1 }
  exit 0
}

# ---------------------------------------------------------------- helpers ----
# Write-Host, not Write-Output: Invoke-Compile's return value is consumed by an
# `if` test, and Write-Output would be captured into that value instead of the
# console. Add-Content retries: summary.txt is occasionally locked for a few
# seconds by an external process (indexer/AV) on this machine.
function Write-Result([string]$line) {
  for ($i = 0; $i -lt 20; $i++) {
    try {
      Add-Content -Path $Summary -Value $line -Encoding ascii -ErrorAction Stop
      break
    } catch {
      Start-Sleep -Milliseconds 250
    }
  }
  Write-Host $line
}

function Get-DefSet([int]$g, [int]$l, [int]$m) {
  $pw = 16
  if ($g -eq 3) { $pw = 32 }
  if ($g -ge 4) { $pw = 64 }
  $rq = ""
  if ($g -eq 3) { $rq = "RIVET_RQ_WIDE" }
  if ($g -ge 4) { $rq = "RIVET_RQ_G4" }
  return @{ PipeW = $pw; Rq = $rq; Fingerprint = "GEN=$g LANES=$l MODE=$m PIPE_W=$pw RQ=$rq" }
}

function Get-AxiW([int]$g) {
  # Mirrors rivet_pkg::rivet_axi_data_width (rivet_pkg.sv:651).
  if ($g -ge 4) { return 256 }
  if ($g -ge 3) { return 128 }
  return 64
}

# ------------------------------------------------------- gate synthesis -----
# Gate level: post-synthesis netlist of rivet_pcie_ctrl, one per
# (GEN, LANES, MODE). OOC synth with -flatten_hierarchy none so the TB's
# hierarchical forces/probes (dut.u_tl_cfg.*, dut.u_mac.*, dut.g_rqNN.u_tl_rq)
# keep resolving against the netlist.

# All synthesis inputs: filelists + everything they pull in. Fingerprinting
# them means an RTL change triggers a re-synth of every gate config.
function Get-RtlFingerprint {
  $items = @()
  $items += Get-Item (Join-Path $Root "rtl\filelist_core.f"), (Join-Path $Root "rtl\filelist_cdc.f")
  foreach ($d in @("rtl\pcie_ctrl",
                   "third_party\ref\common_cells\src",
                   "third_party\ref\tech_cells_generic\src\rtl",
                   "third_party\ref\verilog-axis\rtl")) {
    $p = Join-Path $Root $d
    if (Test-Path $p) { $items += Get-ChildItem -Path $p -Recurse -File -Include *.sv, *.v, *.f }
  }
  $sb = New-Object System.Text.StringBuilder
  foreach ($f in ($items | Sort-Object FullName)) {
    [void]$sb.Append(("{0}|{1}|{2};" -f $f.FullName.Substring($Root.Length), $f.Length, $f.LastWriteTimeUtc.Ticks))
  }
  return $sb.ToString()
}

# Copy rivet_mac.sv with (* keep *) on every internal net the TB forces or
# probes. The aspm/hot_reset/link_disable/margin_msg nets are
# constant-driven assigns that synthesis would otherwise tie off and delete
# (breaking the TB's force), and the sym_rx_*/rx_* probe nets would lose
# their names. Patched copy lives in the netlist dir; the tracked RTL is
# untouched. Returns the copy path, or $null on a count mismatch.
function New-KeepMac([string]$dst) {
  $src = Join-Path $Root "rtl\pcie_ctrl\mac\rivet_mac.sv"
  $text = Get-Content -Path $src -Raw
  $sigs = @('aspm_l0s_req', 'aspm_l1_req', 'hot_reset_req', 'link_disable_req',
            'margin_msg', 'sym_rx_data_raw', 'sym_rx_valid_raw',
            'rx_lane_num', 'rx_rate_id', 'rx_link_num')
  $pat = '(?m)^(\s*)logic(\s+\[[^\]]*\])?\s+(' + ($sigs -join '|') + ')\s*;'
  $re = [regex]$pat
  $n = $re.Matches($text).Count
  if ($n -ne $sigs.Count) {
    Write-Result ("SYNTH FAIL rivet_mac keep patch matched {0} of {1} signals - rivet_mac.sv layout changed, update New-KeepMac" -f $n, $sigs.Count)
    return $null
  }
  $new = $re.Replace($text, '$1(* keep = "true" *) logic$2 $3;')
  Set-Content -Path $dst -Value $new -Encoding ASCII
  return $dst
}

# Copy rivet_pcie_ctrl.sv with (* keep *) on dll_to_tl_fc. The TB forces
# dll_to_tl_fc.fc_init_done / .cl.cpl[hd]_inf; on some configs synthesis merges
# fc_init_done into an equivalent net (tx_gate_ready) and the force target
# disappears. Patched copy lives in the netlist dir; the tracked RTL is
# untouched. Returns the copy path, or $null on a count mismatch.
function New-KeepCtrl([string]$dst) {
  $src = Join-Path $Root "rtl\pcie_ctrl\rivet_pcie_ctrl.sv"
  $text = Get-Content -Path $src -Raw
  $re = [regex]'(?m)^(\s*)(rivet_dll_tl_fc_sb_t\s+dll_to_tl_fc\s*;)'
  $n = $re.Matches($text).Count
  if ($n -ne 1) {
    Write-Result ("SYNTH FAIL rivet_pcie_ctrl keep patch matched {0} of 1 signals - layout changed, update New-KeepCtrl" -f $n)
    return $null
  }
  $new = $re.Replace($text, '$1(* keep = "true" *) $2')
  Set-Content -Path $dst -Value $new -Encoding ASCII
  return $dst
}

# write_verilog bakes the generics in and emits no parameter ports, but
# rivet_tb_top instantiates with #(MODE(...), GEN(...), ...) — named override
# of a nonexistent parameter is a compile error. Re-add them as inert dummies
# (values already baked into the port widths / logic). Also validates that the
# hierarchy the TB reaches into actually survived synthesis.
function New-GateParams([string]$raw, [string]$net, [int]$axiw) {
  $lines = Get-Content $raw
  $idx = -1
  for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^\s*module\s+rivet_pcie_ctrl\s*(\(|$)') { $idx = $i; break }
  }
  if ($idx -lt 0) {
    Write-Result "SYNTH FAIL netlist: 'module rivet_pcie_ctrl' header not found"
    return $null
  }
  $hdr = @(
    "module rivet_pcie_ctrl #(",
    "  parameter MODE = 0,",
    "  parameter GEN = 2,",
    "  parameter LANES = 1,",
    "  parameter AXI_DATA_WIDTH = 64,",
    "  parameter PIPE_DATA_WIDTH = 16,",
    "  parameter LTSSM_TIMER_SCALE = 1,",
    "  parameter N_TS1_POLLING = 1024)"
  )
  if ($lines[$idx] -match '\(\s*$') {
    $lines[$idx] = ($hdr -join "`n") + " ("
  } elseif ($lines[$idx] -match '\(') {
    # "module rivet_pcie_ctrl (ports...)" inline — replacing the line would
    # drop the port list. write_verilog has never emitted this; fail loudly.
    Write-Result ("SYNTH FAIL netlist: unexpected inline module header: {0}" -f $lines[$idx].Trim())
    return $null
  } else {
    $lines[$idx] = ($hdr -join "`n")
  }
  $text = $lines -join "`n"
  $rq = "g_rq64"
  if ($axiw -ge 256) { $rq = "g_rq256" }
  elseif ($axiw -ge 128) { $rq = "g_rq128" }
  foreach ($needle in @("u_tl_cfg", "u_mac", "u_pipe_adapter", $rq,
                        "aspm_l0s_req", "sym_rx_valid_raw", "dll_to_tl_fc[fc_init_done]",
                        "parameter LTSSM_TIMER_SCALE")) {
    if ($text -notmatch [regex]::Escape($needle)) {
      Write-Result ("SYNTH FAIL netlist: expected '{0}' missing after synth (hierarchy/keep lost - check synth log)" -f $needle)
      return $null
    }
  }
  Set-Content -Path $net -Value $lines -Encoding ASCII
  return $net
}

# Synthesize (or reuse) the gate netlist for one config. Returns the netlist
# path, or $null on failure.
function Invoke-GateSynth([int]$g, [int]$l, [int]$m, [int]$axiw, [int]$pw) {
  $nd  = Join-Path $Out ("gate_netlists\g{0}_x{1}_m{2}" -f $g, $l, $m)
  $net = Join-Path $nd "rivet_pcie_ctrl.v"
  $fp  = "SYNTH KEEP=2 GEN=$g LANES=$l MODE=$m AXI=$axiw PIPE=$pw " + (Get-RtlFingerprint)
  $fpFile = Join-Path $nd "synth.txt"
  if (-not $Force -and (Test-Path $net) -and (Test-Path $fpFile) -and
      ((Get-Content $fpFile -Raw -ErrorAction SilentlyContinue) -replace "`r|`n", "") -eq $fp) {
    Write-Result ("SYNTH REUSE gen={0} lanes={1} mode={2}" -f $g, $l, $m)
    return $net
  }

  New-Item -ItemType Directory -Force -Path $nd | Out-Null
  $raw = Join-Path $nd "rivet_pcie_ctrl.raw.v"
  $ok  = Join-Path $nd "synth.ok"
  $mac = Join-Path $nd "rivet_mac_keep.sv"
  $ctrl = Join-Path $nd "rivet_pcie_ctrl_keep.sv"
  Remove-Item $raw, $ok, $net -Force -ErrorAction SilentlyContinue

  if (-not (New-KeepMac $mac)) { return $null }
  if (-not (New-KeepCtrl $ctrl)) { return $null }

  $tcl = Join-Path $PSScriptRoot "synth_gate.tcl"
  $vivado = Join-Path $env:XILINX_VIVADO "bin\vivado.bat"
  if (-not (Test-Path $vivado)) {
    Write-Result ("SYNTH FAIL vivado missing: {0}" -f $vivado)
    return $null
  }
  $vlog = Join-Path $Out ("synth_g{0}_x{1}_m{2}.log" -f $g, $l, $m)
  # Vivado's helper process occasionally races on its own script files
  # ("couldn't read file .../scripts/rt/data/common.tcl" ~14s in, file exists).
  # Transient - retry up to 3 times before giving up.
  $vargs = @("-mode", "batch", "-nojournal", "-log", $vlog,
             "-source", $tcl, "-tclargs",
             "$g", "$l", "$m", "$axiw", "$pw", $nd, $mac, $ctrl)
  $okRun = $false
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    Remove-Item "$vlog.out", "$vlog.err" -Force -ErrorAction SilentlyContinue
    # Start-Process does no argument escaping and ignores Push-Location:
    # every path is absolute and -WorkingDirectory pins the repo root (the
    # TCL reads rtl/filelist_core.f relative to it).
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $proc = Start-Process -FilePath $vivado -ArgumentList $vargs -NoNewWindow -PassThru `
      -WorkingDirectory $Root -RedirectStandardOutput "$vlog.out" -RedirectStandardError "$vlog.err"
    $timedOut = -not $proc.WaitForExit(1800 * 1000)
    if ($timedOut) {
      try { $proc.Kill() } catch { }
      try { $proc.WaitForExit(5000) } catch { }
    }
    $sw.Stop()
    if (-not $timedOut -and (Test-Path $ok) -and (Test-Path $raw)) { $okRun = $true; break }
    if ($attempt -lt 3) {
      Write-Result ("SYNTH RETRY gen={0} lanes={1} mode={2} attempt {3} failed ({4:N0}s)" -f `
        $g, $l, $m, $attempt, $sw.Elapsed.TotalSeconds)
    }
  }

  if (-not $okRun) {
    $why = "synth did not finish"
    if ($timedOut) { $why = "timeout after 1800s" }
    Write-Result ("SYNTH FAIL gen={0} lanes={1} mode={2} ({3}, see {4}, {5:N0}s)" -f `
      $g, $l, $m, $why, (Split-Path $vlog -Leaf), $sw.Elapsed.TotalSeconds)
    return $null
  }

  if (-not (New-GateParams $raw $net $axiw)) { return $null }

  Set-Content -Path $fpFile -Value $fp -Encoding ascii
  Write-Result ("SYNTH PASS gen={0} lanes={1} mode={2} axi={3} pipe={4} netlist={5:N1}MB ({6:N0}s)" -f `
    $g, $l, $m, $axiw, $pw, ((Get-Item $net).Length / 1MB), $sw.Elapsed.TotalSeconds)
  return $net
}

# Hash of every file a UVM compile reads: the RTL set plus the bench.
function Get-SrcHash {
  $s = Get-RtlFingerprint
  $items = @()
  foreach ($d in @("rtl\interfaces", "rtl\phy", "tb\uvm")) {
    $p = Join-Path $Root $d
    if (Test-Path $p) { $items += Get-ChildItem -Path $p -Recurse -File -Include *.sv, *.svh, *.v, *.f }
  }
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append($s)
  foreach ($f in ($items | Sort-Object FullName)) {
    [void]$sb.Append(("{0}|{1}|{2};" -f $f.FullName.Substring($Root.Length), $f.Length, $f.LastWriteTimeUtc.Ticks))
  }
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $h = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($sb.ToString()))
  return ([System.BitConverter]::ToString($h) -replace "-", "").Substring(0, 16)
}

function Invoke-Compile([int]$g, [int]$l, [int]$m, [string]$work) {
  $d = Get-DefSet $g $l $m
  # Reuse a work library only if the defines and every compiled source
  # (RTL, interfaces, UVM bench) are unchanged.
  $fp = $d.Fingerprint + " SRC=" + (Get-SrcHash)
  if ($Gate) { $fp += " GATE=2" }   # gate libs never reuse an RTL (or pre-gate) lib; bump with the synth keep set
  $fpFile = Join-Path $work "defines.txt"
  if (-not $Force -and (Test-Path (Join-Path $work "_info")) -and (Test-Path $fpFile)) {
    if (((Get-Content $fpFile -Raw) -replace "`r|`n", "").Trim() -eq $fp) {
      Write-Result ("COMPILE REUSE gen={0} lanes={1} mode={2}" -f $g, $l, $m)
      return $true
    }
  }
  if (Test-Path $work) { Remove-Item -Recurse -Force $work }

  $sfx = ""
  if ($Gate) { $sfx = "_gate" }
  $vlogLog = Join-Path $Out ("vlog_g{0}_x{1}_m{2}{3}.log" -f $g, $l, $m, $sfx)
  & vlib $work *> $vlogLog
  if ($LASTEXITCODE -ne 0) { Write-Result "COMPILE FAIL vlib gen=$g lanes=$l mode=$m"; return $false }
  & vmap work $work *>> $vlogLog
  if ($LASTEXITCODE -ne 0) { Write-Result "COMPILE FAIL vmap gen=$g lanes=$l mode=$m"; return $false }

  $vargs = @(
    "-sv", "-work", "work",
    "+define+RIVET_TB_LANES=$l",
    "+define+RIVET_TB_MODE=$m",
    "+define+RIVET_TB_GEN=$g",
    "+define+RIVET_TB_PIPE_W=$($d.PipeW)"
  )
  if ($d.Rq -ne "") { $vargs += "+define+$($d.Rq)" }
  $vargs += @(
    "+incdir+tb/uvm",
    "+incdir+rtl/interfaces",
    "+incdir+rtl/pcie_ctrl",
    "+incdir+third_party/ref/common_cells/include"
  )
  if ($env:UVM_HOME -and (Test-Path (Join-Path $env:UVM_HOME "src"))) {
    $vargs += "+incdir+$($env:UVM_HOME)\src"
  }

  $filelist = "tb/uvm/filelist_uvm.f"
  if ($Gate) {
    # Gate level: swap the RTL controller for its post-synthesis netlist.
    $netlist = Invoke-GateSynth $g $l $m (Get-AxiW $g) $d.PipeW
    if (-not $netlist) {
      Write-Result ("COMPILE FAIL gate synth gen={0} lanes={1} mode={2}" -f $g, $l, $m)
      return $false
    }
    # RIVET_GATE_NETLIST: TB uses the escaped-name RIVET_RQ_INST variant
    # (Vivado collapses generate scopes into dotted instance names).
    # glbl: unisim primitives reference glbl.GSR; Xilinx standard is to
    # compile glbl.v and run it as a second top-level module.
    $glbl = Join-Path $env:XILINX_VIVADO "data\verilog\src\glbl.v"
    if (-not (Test-Path $glbl)) {
      Write-Result ("COMPILE FAIL glbl.v missing: {0}" -f $glbl)
      return $false
    }
    $filelist = "tb/uvm/filelist_gate.f"
    $vargs += "+define+RIVET_GATE_NETLIST"
    $vargs += @("-f", $filelist, $netlist, $glbl)
  } else {
    $vargs += @("-f", $filelist)
  }

  & vlog @vargs *>> $vlogLog
  if ($LASTEXITCODE -ne 0) { Write-Result "COMPILE FAIL vlog gen=$g lanes=$l mode=$m"; return $false }

  Set-Content -Path $fpFile -Value $fp -Encoding ascii
  Write-Result ("COMPILE PASS gen={0} lanes={1} mode={2}" -f $g, $l, $m)
  return $true
}

function Invoke-Test($t) {
  $sfx = ""
  if ($Gate) { $sfx = "_gate" }
  if ($t.Seed -gt 0) { $sfx += "_s$($t.Seed)" }
  $log = Join-Path $Out ("{0}{1}.log" -f $t.Name, $sfx)
  $errLog = "$log.err"
  if (Test-Path $log) { Remove-Item $log -Force }
  if (Test-Path $errLog) { Remove-Item $errLog -Force }

  $vsimArgs = @(
    "-c", "work.rivet_tb_top"
  )
  if ($Gate) { $vsimArgs += @("work.glbl") }   # second top: unisims reference glbl.GSR
  # glbl holds GSR asserted for ROC_WIDTH=100000ps=100ns; every unisim FDCE is
  # forced to INIT during that window, so the netlist's reset synchronizer cannot
  # shift until t=100ns (RTL flops are not GSR-gated and release at t=55ns).
  # Tests that drive stimulus early (e.g. gen3_block rx words at t=58-77ns) then
  # hit a still-reset DUT. Shorten GSR to 1ns so gate reset release matches RTL.
  if ($Gate) { $vsimArgs += @("-GROC_WIDTH=1000") }
  $vsimArgs += @("-L", "mtiUvm")
  if ($Gate) { $vsimArgs += @("-L", "unisims_ver") }   # gate primitives (LUT/FD/CARRY...)
  if ($t.Seed -gt 0) { $vsimArgs += @("-sv_seed", "$($t.Seed)") }
  $vsimArgs += @(
    "-suppress", "7061",
    "+UVM_TESTNAME=$($t.Name)",
    # Start-Process joins ArgumentList with spaces and does no escaping, so the
    # -do script keeps its own double quotes.
    "-do", '"run -all; quit -f"'
  )

  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $proc = Start-Process -FilePath $Vsim -ArgumentList $vsimArgs -NoNewWindow -PassThru `
    -RedirectStandardOutput $log -RedirectStandardError $errLog
  $timedOut = -not $proc.WaitForExit($TimeoutSec * 1000)
  if ($timedOut) {
    try { $proc.Kill() } catch { }
    try { $proc.WaitForExit(5000) } catch { }
  }
  $sw.Stop()

  if ((Test-Path $errLog) -and ((Get-Item $errLog).Length -gt 0)) {
    Add-Content -Path $log -Value "--- stderr ---" -Encoding ascii
    Get-Content $errLog | Add-Content -Path $log -Encoding ascii
  }

  $err = -1
  $fat = -1
  $simTime = ""
  $text = Get-Content -Path $log -Raw -ErrorAction SilentlyContinue
  if ($text) {
    $mErr = [regex]::Matches($text, "UVM_ERROR\s*:\s*(\d+)")
    $mFat = [regex]::Matches($text, "UVM_FATAL\s*:\s*(\d+)")
    if ($mErr.Count -gt 0) { $err = [int]$mErr[$mErr.Count - 1].Groups[1].Value }
    if ($mFat.Count -gt 0) { $fat = [int]$mFat[$mFat.Count - 1].Groups[1].Value }
    $mTime = [regex]::Matches($text, "Time:\s*([\d.]+)\s*(fs|ps|ns|us|ms|s)\b")
    if ($mTime.Count -gt 0) { $simTime = $mTime[$mTime.Count - 1].Groups[1].Value + " " + $mTime[$mTime.Count - 1].Groups[2].Value }
  }

  # Windows PowerShell 5.1 never fills in Start-Process's ExitCode (verified
  # against `cmd /c exit 5`), so status comes from the UVM report in the log.
  # No report at all = vsim never really ran (bad test name, elab error).
  $hasReport = $false
  if ($text -and ($text -match "UVM Report Summary")) { $hasReport = $true }

  $status = "FAIL"
  if ($timedOut) { $status = "TIMEOUT" }
  elseif (-not $hasReport) { $status = "VSNORUN" }
  elseif (($err -eq 0) -and ($fat -eq 0)) { $status = "PASS" }
  # RTL assertions ($error in rtl/) print "** Error:" lines that the UVM
  # report does not count. Any of them fails the test.
  if ($status -eq "PASS" -and $text -and ($text -match "(?m)^# \*\* Error: ")) { $status = "FAIL" }

  $isKnown = $KnownFail -contains $t.Name
  if ($isKnown) {
    if ($status -eq "PASS") { $status = "XPASS" } else { $status = "KNOWNFAIL" }
  }

  $wall = [math]::Round($sw.Elapsed.TotalSeconds, 1)
  $csvLine = "{0},{1},{2},{3},{4},{5},{6},{7},{8},{9},{10}" -f `
    $t.Name, $t.Gen, $t.Lanes, $t.Mode, $t.Group, $t.Tier, $status, $err, $fat, $wall, $t.Name + $sfx + ".log"
  for ($i = 0; $i -lt 20; $i++) {
    try {
      Add-Content -Path $Csv -Value $csvLine -Encoding ascii -ErrorAction Stop
      break
    } catch { Start-Sleep -Milliseconds 250 }
  }

  $tag = switch ($status) {
    "PASS" { "RESULT PASS" }
    "XPASS" { "RESULT XPASS  (known-fail test now passes)" }
    "KNOWNFAIL" { "RESULT KNOWNFAIL (expected)" }
    "TIMEOUT" { "RESULT FAIL   (timeout after $TimeoutSec s)" }
    "VSNORUN" { "RESULT FAIL   (no UVM report in log)" }
    default { "RESULT FAIL   (uvm_error=$err uvm_fatal=$fat)" }
  }
  Write-Result ("{0} {1} gen={2} lanes={3} mode={4} sim={5} wall={6}s" -f `
      $tag, $t.Name, $t.Gen, $t.Lanes, $t.Mode, $simTime, $wall)
  $script:LastStatus = $status
}

# ---------------------------------------------------------------- run --------
# Truncate the run outputs, retrying if an external process holds the file.
foreach ($f in @($Summary, $Csv)) {
  for ($i = 0; $i -lt 20; $i++) {
    try {
      if ($f -eq $Summary) { Set-Content -Path $f -Value "" -Encoding ascii -ErrorAction Stop }
      else { Set-Content -Path $f -Value "test,gen,lanes,mode,group,tier,status,uvm_error,uvm_fatal,wall_sec,log" -Encoding ascii -ErrorAction Stop }
      break
    } catch { Start-Sleep -Milliseconds 250 }
  }
}

$Elabs = [ordered]@{}
foreach ($t in $Filtered) {
  $k = "g{0}_x{1}_m{2}" -f $t.Gen, $t.Lanes, $t.Mode
  if (-not $Elabs.Contains($k)) { $Elabs[$k] = @() }
  $Elabs[$k] += $t
}

$pass = 0; $fail = 0; $known = 0; $skip = 0
$runStart = Get-Date

foreach ($k in $Elabs.Keys) {
  $t0 = $Elabs[$k][0]
  $work = Join-Path $Out $k
  if ($Gate) { $work = Join-Path $Out ($k + "_gate") }
  if (-not (Invoke-Compile $t0.Gen $t0.Lanes $t0.Mode $work)) { $skip += $Elabs[$k].Count; continue }
  & vmap work $work | Out-Null
  foreach ($t in $Elabs[$k]) {
    Invoke-Test $t
    switch ($script:LastStatus) {
      "PASS" { $pass++ }
      "XPASS" { $pass++ }
      "KNOWNFAIL" { $known++ }
      default { $fail++ }
    }
  }
}

$elapsed = [math]::Round(((Get-Date) - $runStart).TotalSeconds, 1)
Write-Result ("SUMMARY pass={0} fail={1} knownfail={2} skipped={3} elapsed={4}s" -f $pass, $fail, $known, $skip, $elapsed)
Write-Output ("CSV: {0}" -f $Csv)

# A configuration that did not compile leaves its tests unrun: not a pass.
if (($fail -gt 0) -or ($skip -gt 0)) { exit 1 }
exit 0

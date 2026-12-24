# Verification

To install the tools and run these tests on your own machine, start with [verification-setup.md](verification-setup.md).

## Principle

**Verification before features.** Primary DUT is **`rivet_pcie_ctrl`** at PIPE (Questa UVM). Verilator is lint/elaborate; Vivado BFM is complementary. Default elaboration is **Gen2**. Gen3 and Gen4 x4 are closed for EP, RC, USP, and DSP, including Phase 8 config, CplD, directed reset, the posted forwarder, and equalization. Next is the Gen5 backlog — [gen-evolution.md](gen-evolution.md).

Primary verified width: **×4** through Gen4 for EP, RC, USP, and DSP. Default elaboration remains Gen2. ×1/×2 remain fast regression.

## Tracks

| Track | Tool | Role |
|-------|------|------|
| **Primary** | QuestaSim + UVM | Regression on **`rivet_pcie_ctrl`** at PIPE |
| **Fast smoke** | Verilator | Lint / elaborate controller |
| **Synth sanity** | Yosys | Open synth of controller stub |
| **Side-path** | Vivado BFM → Questa | Complementary; not a UVM substitute |

### BFM scripts

```powershell
.\scripts\sim_bfm_pg239.ps1 -Dut rivet   # Stage-2 dual link_up @ ×4
.\scripts\sim_bfm_pg213.ps1 -Dut rivet   # BAR0 PIO readback and Class A to E
```

### openPCIE_BFM cross-check

The Gen2 x4 endpoint also runs against the root-complex model of [openPCIE_BFM](https://github.com/chili-chips/openPCIE_BFM), on Verilator under WSL or Linux. The model enumerates the endpoint, moves traffic and injects faults, and its checker tests each Rivet response against a PCIe rule.

```bash
bash scripts/sim_openpcie_bfm.sh --pipe-scramble RUN_US=12000
```

`scripts/bfm_openpcie/fetch.sh` clones the BFM at commit `e38f4cc8829700c186deb464cb13fe9311be24ee` into `build/openpcie_bfm/` and builds it. The BFM is GPL-3.0-or-later and BSD-3-Clause licensed, so none of its files are committed here. Rivet's bench (`tb/openpcie/`) and scripts are Apache-2.0 and reference the BFM only by path. The log is `build/openpcie_rivet/run.scr.log`.

**Status: the run passes.** The model runs to its end (about 6 ms of simulated time) and reports `RC MODEL RESULT: PASS`, with 0 violations of the 114 rules in profile `full`.

The run found these Rivet bugs, all now fixed:

| Rule | Spec | What was wrong |
|---|---|---|
| PL.LOOPBACK | 4.2.6.10 | No Loopback slave: the run stopped at its loopback stage |
| TL.ERR-MSG | 6.2.5 | ERR_COR, ERR_NONFATAL and ERR_FATAL Messages were not sent |
| CFG.ERR-STATUS | 6.2.3.2.4 | Device Status did not follow each error's severity under Role-Based Error Reporting |
| TL.CPL-MATCH | 2.2.8 | The example app completed Messages, and a MsgD wrote its payload to memory |
| TL.DIGEST-RX | 2.2.3 | A TLP Digest in a beat of its own was parsed as the next header |
| TL.CPL-TC-ATTR | 2.2.9 | A configuration Completion did not copy the request's TC and Attr |
| TL.MALFORMED | 2.2.1, 2.2.8 | Undefined types, Messages on a TC other than 0, and a Length or TD that disagrees with the received TLP were not Malformed |
| PL.TS-SHORT | 4.2.6.4.1 | Recovery.RcvrLock moved on after 2 TSs, not 8 consecutive on every lane |
| PL.FRAMING | 4.2.2 | Leaving L0 cut off the TLP on the wire, with no END |
| PM.L1-ENTRY, PM.L23 | 5.3.2.1, 5.3.2.3 | L1 in D3hot and L2/L3 Ready after a PME_TO_Ack were not implemented |
| FC.INIT-ORDER | 3.3.1 | An UpdateFC from before L2/L3 Ready went out ahead of InitFC1 on the next link |

PM and the Loopback slave have no UVM test, because the UVM link partner has no PM or Loopback master; this run is their test. Each other fix has a UVM or unit test in the regression.

---

## Regression

`scripts/regr/` runs the UVM suite in batches. Outputs go to `build/questa_regr/`.

| Command | What it runs |
|---|---|
| `scripts\regr\run_regr.ps1 -List` | Print the test manifest (name, generation, lanes, mode, group) |
| `scripts\regr\run_regr.ps1` | Every smoke test on the RTL controller |
| `scripts\regr\run_regr.ps1 -Gen 2 -Mode 0 -Test memwr` | A filtered subset (generation, mode, lanes, name substring, `-Group`) |
| `scripts\regr\run_regr.ps1 -Gate` | The same tests with `rivet_pcie_ctrl` replaced by its out-of-context **post-synthesis** netlist (`synth_gate.tcl`, Vivado). This catches synthesis mismatches and X-propagation; it is not a post-route or timing simulation |
| `scripts\regr\run_gate.ps1` | The implemented VCU118 top (post-route functional netlist from `fpga\vcu118\export_funcsim.cmd`, no SDF) against the AMD PG213 Root Port model |
| `scripts\regr\run_gate.ps1 -Rtl` | The same board bench with the VCU118 top compiled from RTL. It needs no Vivado build and runs the top's simulation-only reset-order check |

Each run writes `summary.txt` (or `summary_gate.txt`) with one `RESULT` line per test and a final `SUMMARY pass=… fail=…` line. An RTL assertion that prints `** Error:` fails its test, even when the UVM report counts no error.

`scripts\sim_dll_tlp_rx.ps1` (Verilator) is a random unit test of the DLL TLP receiver against an independent model: bad LCRC, duplicate and skipped sequence numbers, PHY errors, EDB, oversize frames, frames cut off with no end, and backpressure. It covers three receiver bugs found while closing timing: a withdrawn completion could take the last beat of the TLP before it, a frame cut off by link down could be continued by the next frame, and a cut-off oversize frame cost the next good one a Nak. It also counts Naks: one for a fault, then none until the expected TLP arrives.

`scripts\sim_dll_partner.ps1` (Verilator) drives the DLL as a link partner would, at 64, 128 and 256 bits: one bad TLP with seven good ones already behind it must bring one Nak, and flow control initialization must finish when an InitFC1 or InitFC2 is lost or a TLP comes early.

`scripts\sim_descramble_skp.ps1` (Verilator) sends SKP sets of 1 to 5 symbols through the 8b/10b descrambler, on either symbol of the word, with data right behind them.

`scripts\sim_os_rx_eq.ps1` (Verilator) sends standard TSs, EQ TS1s and EQ TS2s through the 8b/10b training-set receiver, on either symbol of the word, and checks the count and the preset of each lane.

`scripts\sim_ltssm_rate.ps1` (Verilator) checks that a speed change goes to the highest common rate in one step (2.5 to 8.0 GT/s with `GEN=3`). It also checks what the LTSSM does when a link does not hold at 5.0 GT/s: back to 2.5 GT/s, Detect only if that fails too, and a Detect.Quiet of at least 1 ms after a Hot Reset at 5.0 GT/s. Its PHY model takes one request at a time and rejects a transmitter that starts before P0 is reported, out of Detect, L1 and L0s. A PHY that never reports a power change must not stop the link.

Every UVM test has the same PHY rules at the PIPE pins (`tb/uvm/agents/rivet_pipe_power.sv`).

`scripts\sim_dll_retry_full.ps1` (Verilator) runs two DLLs against each other with Acks that come late or not at all, until the 16-TLP retry buffer is full, for the 64-, 128- and 256-bit transmitters. A TLP must never pause between its first and last beat, and lost Acks must end in a replay. It covers a fault that needed a slow link partner: the buffer reported full on the first word of its 16th TLP, which cut that TLP off on the wire, and with its Acks lost the transmitter never went idle to replay. A slot is now reserved when a TLP starts, and only new TLPs wait. `smoke_dl_retry_full_gen2_x4` checks the same at the full controller.

`smoke_dl_replay_gen3_x4` and `smoke_dl_replay_gen4_x4` send bursts of writes from 1 to 128 DW at 8.0 and 16.0 GT/s: undisturbed, with the Acks withheld until the replay timer expires, and with a Nak. The link partner checks the LCRC of every TLP, first sent or replayed, and that `TxDataValid` never drops inside one. The performance tests make the same checks. They cover three faults: at 8.0 GT/s the last beat of every TLP, with its LCRC, went out as zeros; the wide transmitters replayed 8 bytes per cycle whatever the link needed; and at 16.0 GT/s the MAC dropped `TxDataValid` to wait for a late last beat.

The same two tests then send a bad framing token. The link must go through Recovery and carry traffic again.

`scripts\sim_mac_blk.ps1` (Verilator) compares every symbol the MAC sends at 8.0 and 16.0 GT/s, at x4, x2 and x1 and with an x4 port in an x2 or x1 link, with an independent model of the standard (`tb/common/rivet_blk_model_pkg.sv`): sync headers, EIEOS, SDS, SKP content and interval, scrambling, and DC balance. It then sends the stream back through a model of the PHY's elastic buffer, which changes the length of the SKP sets, and checks the receiver. A model of the PHY's transmit side takes 64 words in 65 cycles and fails on a word that is lost or missing. It also reads the framing tokens from the stream, checks that each one starts on a DW, and compares every TLP and DLLP with the one sent. The UVM link partner uses the same model, so every Gen3 and Gen4 UVM test checks Rivet's blocks too.

`scripts\sim_mac_eq.ps1` (Verilator) runs the LTSSM and the equalization logic as an Endpoint (x1, x2, x4) and as a Root Port against a model of the partner and of the PHY's equalization ports (`tb/common/rivet_eq_model_pkg.sv`). The partner checks every TS1, asks for presets and coefficients, legal and not, and in other runs leaves out phases 2 and 3 or stops in one phase after another. A link that fails has to come back at 2.5 GT/s without Detect, after the timeout of the standard. `smoke_eq_req_gen3_x4`, `smoke_eq_req_gen4_x4` and their `_rc_x4` versions do the same requests on the whole controller, and every Gen3 and Gen4 UVM test goes through the standard phases.

The `smoke_dl_replay_gen3_x4_at_x2` and `_at_x1` tests repeat the replay test on an x4 port whose partner has two lanes or one, and the `smoke_cq_cc_8dw_gen3_x4_at_x2` and `_at_x1` tests do so for completions.

`smoke_cq_cc_8dw_gen3_x4` and `smoke_cq_cc_8dw_gen4_x4` answer an 8 DW read with one completion. They cover a fault AMD's model showed once the link was up: completions longer than one beat left the transaction layer 8 bytes at a time and had gaps on the link, so the Root Port went to Recovery and got them from the replay.

`scripts\sim_rx_blk.ps1` (Verilator) sends random packed streams to the 128b/130b receiver at every beat width: payload that looks like a token, nullified TLPs, bit errors in STP tokens, bad lengths, stray EDB tokens, a missing EDS, an ordered set inside a TLP, and a DLL that stalls until the receive RAM overflows.

Latest RTL result (2026-12-24): 123 of 123 pass.

Latest gate-level result (2026-12-24): 123 of 123 pass, the same tests as the RTL run, on post-synthesis netlists of every configuration in the default set.

### Board netlist against the PG213 Root Port

`scripts\regr\run_gate.ps1` runs the routed VCU118 image as built by `fpga\vcu118\create_project.cmd bfm_funcsim` and `fpga\vcu118\export_funcsim.cmd` (Gen2 x4, 250 MHz PIPE clock). The PG239 PHY stays a black box in that netlist and the flow drops in its behavioral model. The funcsim XDC sets `DONT_TOUCH` on the PHY cell so its pins keep their RTL meaning. Without it, `opt_design` pushes inverters into the PHY netlist and the model sits in reset. The script refuses a netlist whose PHY has gained a synthesized `lopt` pin.

The test, `rivet_board_test0` in `tb/bfm/pg213_ep/rtl/tests.vh`, runs after the bench's Class A check. It enumerates the endpoint, writes and reads back one DW of BAR0 (32-bit, 64 KiB), and reads the debug page ID at BAR0 + `0x8000` and the link register at `0x800C`. It starts once the link has changed from 2.5 to 5.0 GT/s, and the link register must show L0 at 5.0 GT/s. The bench presses CPU_RESET (SW5) once at power-up, while PERST# is low. The debug page resets only from that button. In the RTL run its registers would otherwise stay X, while FPGA flops, and so the netlist, start at 0.

Latest result (2026-12-24, on the RTL of the strategy sweep below): post-route WNS +0.272 ns, WHS +0.010 ns. The link changes to 5.0 GT/s and is in L0 at 120.5 µs, Class A PASS, BAR0 readback `0f96c35a`, debug ID `52495654`, link register `00000310`, `PASS - Test Completed Successfully`. The Root Port's stock system check also prints one `TEST FAIL` line, for Device/Vendor ID. It compares against the AMD sample endpoint's ID, not Rivet's, so it is expected. Class C and D (endpoint-initiated requests) are waived because the lab shell has no bus-master application. UVM and the RTL PG213 flow cover them.

The log also has `RAMB36E2-11` Memory Collision errors from the two async FIFOs between the PIPE and user clocks (`u_cdc_cq`, `u_cdc_cc`). They are harmless. The FIFO reads its next slot all the time, also while it is empty, so the read can meet the write that fills the slot. The write succeeds, and the read data is not marked valid: that needs the write pointer, which arrives two synchronizer stages later, and the slot is then read again. A collision in any other RAM needs a look.

Differences between the simulated board top (`rivet_vcu118_ep_bfm`) and the lab top (`rivet_vcu118_ep`):

| Difference | Simulated | Lab | What it could hide |
|---|---|---|---|
| `LTSSM_TIMER_SCALE` | 500 | 1 | LTSSM timeouts run 500 times faster in simulation. The state sequence is the same, but a timer that is too short or too long in real time shows up only in the lab or in the UVM timer tests |
| `N_TS1_POLLING` | 32 | 1024 | Polling.Active sends fewer TS1s before moving on. A link partner that needs the full 1024 is not exercised here |
| PHY | PG239 behavioral model | PG239 netlist and GTY | GT analog behavior, CDR lock, and the real reset sequence are not simulated |
| `DONT_TOUCH` on the PHY cell | set | not set | The lab build may optimize across the PHY boundary. Function is the same; placement and timing differ slightly from the simulated build |
| No SDF | functional only | real delays | Timing is covered by the post-route timing report, not by this simulation |

### Implementation strategy sweep

`fpga/vcu118/sweep_impl.tcl` implements the Gen2 x4 lab image (with the link ILA) with five Vivado strategies from one synthesis. The bar is WNS of at least +0.100 ns and WHS of at least 0 on every strategy, so a hardware build does not depend on one lucky placement.

Latest result (2026-12-24): **meets the bar** on every strategy.

| Strategy | WNS (ns) | TNS (ns) | WHS (ns) | Meets bar |
|---|---|---|---|---|
| Vivado Implementation Defaults | +0.243 | 0 | +0.011 | yes |
| Performance_Explore | +0.365 | 0 | +0.011 | yes |
| Performance_ExtraTimingOpt | +0.197 | 0 | +0.010 | yes |
| Performance_NetDelay_high | +0.240 | 0 | +0.010 | yes |
| Congestion_SpreadLogic_high | +0.254 | 0 | +0.010 | yes |

The first sweep (2026-12-21) failed the bar: no strategy had the margin, and the worst missed timing by 0.296 ns. The worst paths were in the 250 MHz PIPE clock, and these changes fixed them and the ones that later sweeps found:

| Path | Change | Effect on behavior |
|---|---|---|
| MAC receive deskew | The deskew window closes over two cycles, and COM ages are 3 bits instead of 8 | Lane deskew locks one PIPE clock later |
| DLL x8 TLP receive | Playback tracks the last payload word instead of counting the bytes left, and a fixed byte join replaces the barrel shifter | None: same latency |
| DLL x8 TLP transmit | The next beat is registered, the LCRC of a continued frame and of a new frame are computed side by side, and the checks for room in the assembly buffer are registers | None |
| DLL error report to the config space RAM | The Correctable Error event is registered | Status bits and ERR_COR are one PIPE clock later |
| TL transmit credit check | Credit class and size are decoded before the register slice | None |
| Ordered-set receive | The TS count compares are registers | None |
| LTSSM ordered-set request | The request is a register, decoded from the next state | None |
| Debug reset to the ILA dwell counters | Two registers carry the reset across the device | The counters leave reset two PIPE clocks later (lab image only) |

Where a register now holds a value that used to be decoded in place, a simulation assertion compares it with the plain decode on every cycle.

The last miss was a routing detour rather than logic. A reset register placed close to its load got 3.65 ns of wire, because the router lengthens wires to fix hold and may use any setup slack above zero to do it. The Gen2 builds therefore route with 0.150 ns of extra setup uncertainty and remove it before timing is measured (`fpga/vcu118/route_margin.tcl`). When it was added, on the same placement, that raised the WNS of `Performance_NetDelay_high` from +0.040 ns to +0.200 ns and left WHS at +0.010 ns. The table shows slack against the real clock constraints.

`Performance_ExtraTimingOpt` has the least setup margin. Hold margin is about +0.010 ns on every strategy. Repeat the sweep after any RTL change.

The lab bitstream from `impl.cmd`, built from the same RTL, closes with WNS +0.365 ns and WHS +0.011 ns. `fpga/vcu118/debug/check_ltx.tcl` finds every trigger probe in its `.ltx` file, and `write_cfgmem` makes both flash files from it.

The VCU118 images and their timing were made before the change in [Waking the PHY](mac.md). They need a rebuild to include it.

### Gen3 controller at 250 MHz

`scripts/timing_ooc.tcl` synthesizes and places the controller alone and estimates its setup slack:

```powershell
vivado -mode batch -source scripts/timing_ooc.tcl -tclargs build\timing_gen3 3 4.000 0
```

Latest result (2026-12-24, Gen3 x4 Endpoint, VU9P -2L): WNS +0.352 ns, no failing path. This is an estimate before routing, without the PHY and the board logic. There is no Gen3 board build yet.

The standard equalization had brought it to -0.353 ns. These changes fixed it:

| Path | Change | Effect on behavior |
|---|---|---|
| MAC transmit buffer refill | "RAM empty" is a register | None |
| DLL TLP receive (Gen3 and Gen4 builds) | The LCRC result no longer enables the playback data and counters; they load while playback is idle | None |
| Equalization clear on a state change | The clear is a register, and its flags are masked for that cycle | None |
| Unexpected and poisoned completions to the config space | Both events are registered | Status bits and ERR_COR are one PIPE clock later |

### CDC and methodology review

CDC and methodology review of the Gen2 lab build: no unwaived critical item.

- `report_cdc` had found 28 critical CDC-7 endpoints: PERST# reached the heartbeat counter and the PIO reset synchronizer through one LUT, as an asynchronous reset. Each clock now has its own two-flop reset synchronizer (`prst_sync_q` in the PIPE clock, `urst_sync_q` in the user clock), and only its output drives asynchronous resets in that clock.
- `report_methodology` lists eight critical warnings. All come from the AMD PG239 PHY's own constraints: TIMING-1 and TIMING-3 for `txoutclk` and `intclk`, and TIMING-54 for its scoped clock groups. They are waived in `fpga/vcu118/constraints/vcu118_waivers.xdc`, each with its reason. The IP's files are not changed.

The top also checks its reset order in simulation (`ifndef SYNTHESIS` in `rivet_vcu118_ep.sv`). The controller's PIPE-side reset input must rise only while the PHY reports ready. The controller must leave reset no sooner than 2 PIPE clock cycles after PERST# rises. It must stay in reset whenever PERST# is low. Synthesis removes the check, so `run_gate.ps1 -Rtl` runs it on the board bench with the top compiled from RTL and the PG239 behavioral PHY (`RIVET_PG239_SIM`).

Latest result (2026-12-24): PASS, with no reset order error. The run matches the netlist run: L0 at 5.0 GT/s at 120.5 µs, Class A, BAR0 readback, debug ID, and link register. A copy of the top with the controller's reset inputs tied high trips all three checks.

## MVP Gen2 EP ×4 gate (`mvp-gen2-ep-x4`)

| Gate | Command / token | Status |
|------|-----------------|--------|
| Link L0 | `.\scripts\sim_questa.ps1 ltssm_l0_gen2_x4 4` | PASS |
| DLLP FC | `.\scripts\sim_questa.ps1 smoke_dllp_fc_gen2_x4 4` | PASS |
| cfg_mgmt @ L0 | `.\scripts\sim_questa.ps1 smoke_cfg_mgmt_gen2_x4 4` | PASS |
| RQ MemWr | `.\scripts\sim_questa.ps1 smoke_tlp_rq_memwr_gen2_x4 4` | PASS |
| CQ↔CC | `.\scripts\sim_questa.ps1 smoke_tlp_cq_cc_gen2_x4 4` | PASS |
| RQ↔RC | `.\scripts\sim_questa.ps1 smoke_tlp_rq_rc_gen2_x4 4` | PASS |
| PG213 BAR0 PIO | `.\scripts\sim_bfm_pg213.ps1 -Dut rivet`: Root Port test `rivet_pio_classes_test0` writes 1, 2 and 8 DW, reads every DW back and reads 8 DW in one request | PASS |
| PG213 Class A to E | same run, on a link that has changed to 5.0 GT/s (`-Gen 1` stays at 2.5 GT/s): `Class A` to `Class E PASS`, then `PASS - Test Completed Successfully` | PASS |
| PG213 at 8.0 GT/s | `.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Gen 3`: the same checks at 8.0 GT/s. `-FullEq` makes AMD's model do phases 2 and 3 of the equalization, which it leaves out by default. Run at x4, x2 and x1 (`-Lanes`) and with reversed lanes at x4 and x2 (`-Reverse`), each with and without `-FullEq`: ten runs, last on 2026-12-24 | PASS |
| PG239 Stage-2 | `.\scripts\sim_bfm_pg239.ps1 -Dut rivet` → `Test Completed Successfully (Rivet+PG239 link_up)` | PASS |

```powershell
.\scripts\sim_questa.ps1 ltssm_l0_gen2_x4 4
.\scripts\sim_questa.ps1 smoke_dllp_fc_gen2_x4 4
.\scripts\sim_questa.ps1 smoke_cfg_mgmt_gen2_x4 4
.\scripts\sim_questa.ps1 smoke_tlp_rq_memwr_gen2_x4 4
.\scripts\sim_questa.ps1 smoke_tlp_cq_cc_gen2_x4 4
.\scripts\sim_questa.ps1 smoke_tlp_rq_rc_gen2_x4 4
.\scripts\sim_bfm_pg213.ps1 -Dut rivet
.\scripts\sim_bfm_pg239.ps1 -Dut rivet
```

Annotated tag: **`mvp-gen2-ep-x4`**.

## Phase B UVM (post-MVP)

| Gate | Command | Notes |
|------|---------|-------|
| Recovery → L0 | `.\scripts\sim_questa.ps1 smoke_recovery_l0_gen2_x4 4` | RcvrLock/Cfg/Idle (no Speed) |
| Recovery.Speed | `.\scripts\sim_questa.ps1 smoke_recovery_speed_gen2_x4 4` | Gen1→Gen2 via mutual TS bit 7 |
| Recovery.Speed downshift | `.\scripts\sim_questa.ps1 smoke_recovery_downshift_gen2_x4 4` | Gen1→Gen2, then second Recovery (peer bit 7) → L0 @ Gen1 |
| ASPM Tx_L0s | `.\scripts\sim_questa.ps1 smoke_aspm_l0s_gen2_x4 4` | Forced `aspm_l0s_req`: L0 → `0x15` (EI, P0s) → FTS → L0 |
| ASPM L1 | `.\scripts\sim_questa.ps1 smoke_aspm_l1_gen2_x4 4` | Forced `aspm_l1_req`: L0 → `0x17` → `0x18` (P1) → Detect → L0 (an L1 entered for PM in D3hot exits through Recovery instead) |
| RxStatus error | `.\scripts\sim_questa.ps1 smoke_rxstatus_err_gen2_x4 4` | Peer RxStatus `3'b100` with RxValid high → Recovery → L0 |
| RQ MemWr ×2 | `.\scripts\sim_questa.ps1 smoke_tlp_rq_memwr_gen2_x2 2` | `RIVET_TB_LANES=2` |
| CQ↔CC ×2 | `.\scripts\sim_questa.ps1 smoke_tlp_cq_cc_gen2_x2 2` | `RIVET_TB_LANES=2` |
| M3 link-width ×2 | `.\scripts\sim_questa.ps1 smoke_linkwidth_peer_x2_dut_x4 4` | Peer ×2 vs DUT ×4 → L0 @ width=2 + NLW |
| M3 link-width ×1 | `.\scripts\sim_questa.ps1 smoke_linkwidth_peer_x1_dut_x4 4` | Peer ×1 vs DUT ×4 → L0 @ width=1 + NLW |
| M3 lane reverse ×4 | `.\scripts\sim_questa.ps1 smoke_link_reversed_x4 4` | Peer Lane# 3..0 → L0 @ width=4 + NLW |
| M3 lane reverse ×2 | `.\scripts\sim_questa.ps1 smoke_link_reversed_x2 2` | Peer Lane# 1..0 → L0 @ width=2 + NLW |
| Hot Reset | `.\scripts\sim_questa.ps1 smoke_hot_reset_gen2_x4 4` | TS Hot Reset → Detect → L0 |
| Disabled | `.\scripts\sim_questa.ps1 smoke_disabled_gen2_x4 4` | TS Disable Link → Detect → L0 |
| Mem64 CQ↔CC | `.\scripts\sim_questa.ps1 smoke_tlp_cq_cc_mem64_gen2_x4 4` | Peer MemRd64 → CQ → CC CplD |
| MSI | `.\scripts\sim_questa.ps1 smoke_msi_gen2_x4 4` | cfg MSI + `cfg_interrupt_msi_*` → MemWr |
| MSI-X | `.\scripts\sim_questa.ps1 smoke_msix_gen2_x4 4` | External-table `cfg_interrupt_msix_*` |
| AER | `.\scripts\sim_questa.ps1 smoke_aer_gen2_x4 4` | `cfg_err_*` → outs + Device Status sticky |
| Companion | `.\scripts\sim_questa.ps1 smoke_companion_gen2_x4 4` | CQ NP + RQ tag/seq + `pcie_tfc_*` |
| Perf posted write | `.\scripts\sim_questa.ps1 perf_rq_memwr_gen2_x4 4` | 16× RQ MemWr32, finite-credit peer |
| Perf payload sweep | `.\scripts\sim_questa.ps1 perf_rq_sweep_gen2_x4 4` | 8× MemWr32 at 1..1024 DW (4 B..4096 B); infinite credits and ACK |
| Perf Gen3 payload sweep | `.\scripts\sim_questa.ps1 perf_rq_sweep_gen3_x4 4 0` | Same sizes after Gen3 L0 |
| Perf MemWr64 sweep | `.\scripts\sim_questa.ps1 perf_rq_memwr64_gen2_x4 4` | Same sizes, `addr[63:32]=1` (TLP type 0x60) |
| Perf MemRd sweep | `.\scripts\sim_questa.ps1 perf_rq_memrd_gen2_x4 4` | 8× MemRd32 then 8× MemRd64 at 1..1024 DW; CplD payload on RC |
| Perf read latency | `.\scripts\sim_questa.ps1 perf_rq_rc_lat_gen2_x4 4` | 8× RQ MemRd32 → peer CplD → RC; min/avg/max `user_clk` cycles |
| Perf inbound read | `.\scripts\sim_questa.ps1 perf_cq_cc_gen2_x4 4` | 8× peer MemRd32 → CC CplD; 4 payload bytes per completion |
| Perf credit stall | `.\scripts\sim_questa.ps1 perf_credit_stall_gen2_x4 4` | RQ MemRd while sampling `pcie_tfc_nph_av` |

The performance tests print one `PERF tag=...` line. `user_clk` in `rivet_tb_top` is 4 ns, so a full 64-bit beat is 2000 MB/s. The Gen2 x4 symbol data rate used as `pct_gen2x4` is 2000 MB/s. Read latency includes the PIPE peer. All 12 were run on 24 Dec 2026 with Questa 2024.1 and `vsim -suppress 7061`, and each printed `UVM_ERROR : 0` and `UVM_FATAL : 0`. `rq_stall` and `credit_stall` were 0 in every line. Read results can shift by a few cycles between runs. The sweeps set Device Control `Max_Payload_Size` to fit each payload: left at 128 bytes, the replay timer expires while a much larger TLP is still being sent, and the replays show up as lost throughput.

- `rq_memwr`: 64 bytes, 96 cycles, `mb_s=166.667` (finite-credit peer, not the payload curve)
- `rq_dw1` .. `rq_dw1024` (`perf_rq_sweep_gen2_x4`): `mb_s` 250.000, 500.000, 800.000, 1142.857, 1454.545, 1684.211, 1828.571, 1910.448, 1954.198, 1976.834, 1988.350. `cycles` 32, 32, 40, 56, 88, 152, 280, 536, 1048, 2072, 4120
- `rq64_dw1` .. `rq64_dw1024` (`perf_rq_memwr64_gen2_x4`): `mb_s` 250.000, 500.000, 800.000, 1142.857, 1454.545, 1684.211, 1828.571, 1910.448, 1954.198, 1976.834, 1988.350. `cycles` 32, 32, 40, 56, 88, 152, 280, 536, 1048, 2072, 4120
- `rq_dw1` .. `rq_dw1024` (`perf_rq_sweep_gen3_x4`): `mb_s` 333.333, 666.667, 1333.333, 2000.000, 2666.667, 3200.000, 3555.556, 3764.706, 3878.788, 3938.462, 3968.992. `cycles` 24, 24, 24, 32, 48, 80, 144, 272, 528, 1040, 2064
- `rd64_dw1` .. `rd64_dw1024` (`perf_rq_memrd_gen2_x4`): `mb_s` 84.211, 150.943, 275.862, 450.704, 715.084, 1019.920, 1296.203, 1499.268, 1626.688, 1698.880, 1737.434. `cycles` 95, 106, 116, 142, 179, 251, 395, 683, 1259, 2411, 4715
- `rq_rc_lat`: `lat_n=8`, `lat_min=31`, `lat_avg=31`, `lat_max=36` cycles
- `cq_cc`: 8 CQ and 8 CC, 32 bytes, 318 cycles, `mb_s=25.157` (one read at a time)
- `credit_stall`: `tfc_nph_min=4`

`vsim` without `-suppress 7061` stops in vopt (`vopt-7061` on the sim-only `tlp_ram` initial, then `vopt-2064`). The finite-credit posted-write burst is 16 TLPs so it stays inside the peer's 32 posted header credits. The payload sweep uses a peer that advertises infinite credits and ACKs every TLP.

ASPM requests are tied to 0 in `rivet_mac`; the ASPM smokes drive `rivet_link_status_if.aspm_l0s_req` / `aspm_l1_req`, and `rivet_tb_top` `force`s them onto `dut.u_mac.aspm_*_req`.

Phase 2 Full Gen2 EP (sim) **closed** when the table above is green @ ×4.

## Phase 3 Gen2 port roles (closed 2026-11-23)

The link partner for RC and DSP is the PG213 Endpoint model. UVM mode is the third argument of `sim_questa.ps1` (`RIVET_TB_MODE`).

| Gate | Command / token | Status |
|------|-----------------|--------|
| RC link, hot reset, disable | `.\scripts\sim_bfm_pg213_rc.ps1` | PASS |
| RC CfgRd0 vendor `16'h10EE` | same log, `PASS: Rivet RC + PG213 EP cfg rd0` | PASS |
| Type 1 header | `.\scripts\sim_questa.ps1 smoke_cfg_type1_gen2_rc_x4 4 1` | PASS |
| Config UR | `.\scripts\sim_questa.ps1 smoke_cfg_ur_gen2_rc_x4 4 1` | PASS |
| RC config wire bytes | `.\scripts\sim_questa.ps1 smoke_rc_cfg_gen2_x4 4 1` | PASS |
| Type 0 request alias | `.\scripts\sim_questa.ps1 smoke_cfg_type0_req_gen2_rc_x4 4 1` | PASS |
| USP L0 + Type 0 | `.\scripts\sim_questa.ps1 ltssm_l0_gen2_usp_x4 4 2` | PASS |
| DSP Type 1 + RQ stall | `.\scripts\sim_questa.ps1 ltssm_l0_gen2_dsp_x4 4 3` | PASS |
| DSP link, header, stall | `.\scripts\sim_bfm_pg213_rc.ps1 -Mode 3` | PASS |

## Phase 4 EP Gen3 (closed 2026-11-24)

Endpoint x4, `GEN=3`, 32-bit pipe. Each row printed `UVM_ERROR : 0` on that date. After the receive path accepted all four symbol times, `smoke_gen3_memwr_x4` and `smoke_gen3_cpld_x4` were run again and both printed `UVM_ERROR : 0` and `UVM_FATAL : 0`. The completion smoke printed `rc_match=1`.

Packets use the 128b/130b framing tokens listed in [mac.md](mac.md#data-stream-at-80-and-160-gts). On that date they used a private frame instead. The link partner builds and checks the tokens with its own code: the length, parity, and FCRC of every STP token, zeros between packets, and an EDS token before every ordered set. It sends its own SKP sets the same way.

| Gate | Command | Status |
|------|---------|--------|
| L0 at 8 GT/s | `.\scripts\sim_questa.ps1 smoke_gen3_l0_x4 4 0` | PASS |
| RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen3_memwr_x4 4 0` | PASS |
| RQ MemRd + CplD | `.\scripts\sim_questa.ps1 smoke_gen3_cpld_x4 4 0` | PASS |

`perf_rq_memwr64_gen3_x4` and `perf_rq_memrd_gen3_x4` were run on 24 Dec 2026, from 4 bytes through 4096 bytes. MemWr64 `mb_s`: 333.333, 666.667, 1333.333, 2000.000, 2666.667, 3200.000, 3555.556, 3764.706, 3878.788, 3938.462, 3968.992. `cycles` 24, 24, 24, 32, 48, 80, 144, 272, 528, 1040, 2064. MemRd64 `mb_s`: 86.022, 170.213, 323.232, 556.522, 1032.258, 1651.613, 2327.273, 2951.009, 3401.993, 3663.685, 3796.108. `cycles` 93, 94, 99, 115, 124, 155, 220, 347, 602, 1118, 2158. `rq_stall=0`, `UVM_ERROR : 0`, `UVM_FATAL : 0`.

## Phase 5 EP Gen4 (closed 2026-11-25)

Endpoint x4, `GEN=4`, 64-bit pipe. Each row printed `UVM_ERROR : 0` on that date. `smoke_gen4_cpld_x4` also printed `UVM_FATAL : 0` and `rc_match=1`.

A Gen4 block is eight symbols. Gen3 on that elaboration still uses the low four symbols and still drops `rxstart_block == 2'b10`. The framing tokens are the same as at Gen3. The descrambler takes a new seed on the first block after the electrical-idle gap.

| Gate | Command | Status |
|------|---------|--------|
| L0 at 16 GT/s | `.\scripts\sim_questa.ps1 smoke_gen4_l0_x4 4 0` | PASS |
| RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen4_memwr_x4 4 0` | PASS |
| RQ MemRd + CplD | `.\scripts\sim_questa.ps1 smoke_gen4_cpld_x4 4 0` | PASS |
| Perf MemWr64 sweep | `.\scripts\sim_questa.ps1 perf_rq_memwr64_gen4_x4 4 0` | PASS through 4096 B |
| Perf MemRd64 sweep | `.\scripts\sim_questa.ps1 perf_rq_memrd_gen4_x4 4 0` | PASS through 4096 B |

The user port and the DLL beat are 32 bytes at Gen4. From 32 bytes up the burst packs the next descriptor into the last 16 bytes of each TLP. On 24 Dec 2026 `perf_rq_memwr64_gen4_x4` (8 TLPs after Gen4 L0, 4 ns user clock) printed `mb_s` 888.889, 1777.778, 3555.556, 4923.077, 6095.238, 6918.919, 7420.290, 7699.248, 7846.743, 7922.631, 7961.127. `cycles` 9, 9, 9, 13, 21, 37, 69, 133, 261, 517, 1029. `perf_rq_memrd_gen4_x4` printed MemRd64 `mb_s` 98.765, 202.532, 355.556, 695.652, 1267.327, 2048.000, 3282.051, 4718.894, 5919.075, 6781.457, 7333.930. `cycles` 81, 79, 90, 92, 101, 125, 156, 217, 346, 604, 1117. `rq_stall=0`, `UVM_ERROR : 0`, `UVM_FATAL : 0`.

## Phase 6 Gen3 port roles (closed 2026-11-25)

USP, DSP, and RC at `GEN=3`, x4, 32-bit pipe. Each row printed `UVM_ERROR : 0` and `UVM_FATAL : 0`. USP uses the Endpoint peer. DSP and RC set `peer_upstream` so the peer adopts Link# `8'h00` and Lane# 0..3 and answers equalization as the upstream slave. The same-day EP and Gen2 regressions `smoke_gen3_l0_x4`, `smoke_gen3_memwr_x4`, and `smoke_gen2_x4` also printed `UVM_ERROR : 0` and `UVM_FATAL : 0`.

| Gate | Command | Status |
|------|---------|--------|
| USP L0 | `.\scripts\sim_questa.ps1 smoke_gen3_l0_usp_x4 4 2` | PASS |
| USP RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen3_memwr_usp_x4 4 2` | PASS |
| DSP L0 | `.\scripts\sim_questa.ps1 smoke_gen3_l0_dsp_x4 4 3` | PASS |
| DSP RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen3_memwr_dsp_x4 4 3` | PASS |
| RC L0 | `.\scripts\sim_questa.ps1 smoke_gen3_l0_rc_x4 4 1` | PASS |
| RC RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen3_memwr_rc_x4 4 1` | PASS |

## Phase 7 Gen4 port roles (closed 2026-11-25)

USP, DSP, and RC at `GEN=4`, x4, 64-bit pipe. Each row printed `UVM_ERROR : 0` and `UVM_FATAL : 0`. USP uses the Endpoint peer. DSP and RC set `peer_upstream`. After Gen3 L0 the peer holds TS2 with rate byte `8'h9E` until the electrical-idle gap, then answers the 16 GT/s equalization as the upstream slave. The same-day regressions `smoke_gen4_l0_x4`, `smoke_gen4_memwr_x4`, `smoke_gen3_l0_dsp_x4`, and `smoke_gen2_x4` also printed `UVM_ERROR : 0` and `UVM_FATAL : 0`.

| Gate | Command | Status |
|------|---------|--------|
| USP L0 | `.\scripts\sim_questa.ps1 smoke_gen4_l0_usp_x4 4 2` | PASS |
| USP RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen4_memwr_usp_x4 4 2` | PASS |
| DSP L0 | `.\scripts\sim_questa.ps1 smoke_gen4_l0_dsp_x4 4 3` | PASS |
| DSP RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen4_memwr_dsp_x4 4 3` | PASS |
| RC L0 | `.\scripts\sim_questa.ps1 smoke_gen4_l0_rc_x4 4 1` | PASS |
| RC RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen4_memwr_rc_x4 4 1` | PASS |

## Phase 8 config, completions, reset, switch, EQ (closed 2026-11-25)

RC config Type 0/1, one CplD from USP/DSP/RC, Hot Reset, and Link Disable at 8 GT/s and 16 GT/s. The posted forwarder unit test forwards a MemWr and drops config at 64, 128, and 256 bits. Each row printed `UVM_ERROR : 0` and `UVM_FATAL : 0`, except the forwarder, which printed `PASS`.

| Gate | Command | Status |
|------|---------|--------|
| RC config 8 GT/s | `.\scripts\sim_questa.ps1 smoke_gen3_cfg_rc_x4 4 1` | PASS |
| RC config 16 GT/s | `.\scripts\sim_questa.ps1 smoke_gen4_cfg_rc_x4 4 1` | PASS |
| USP/DSP/RC CplD Gen3 | `smoke_gen3_cpld_usp_x4` mode 2, `smoke_gen3_cpld_dsp_x4` mode 3, `smoke_gen3_cpld_rc_x4` mode 1 | PASS |
| USP/DSP/RC CplD Gen4 | `smoke_gen4_cpld_usp_x4` mode 2, `smoke_gen4_cpld_dsp_x4` mode 3, `smoke_gen4_cpld_rc_x4` mode 1 | PASS |
| Hot Reset / Disable Gen3 | `smoke_hot_reset_gen3_x4` mode 0, `smoke_hot_reset_gen3_rc_x4` mode 1, `smoke_disabled_gen3_x4` mode 0, `smoke_disabled_gen3_rc_x4` mode 1 | PASS |
| Hot Reset / Disable Gen4 | `smoke_hot_reset_gen4_x4` mode 0, `smoke_hot_reset_gen4_rc_x4` mode 1, `smoke_disabled_gen4_x4` mode 0, `smoke_disabled_gen4_rc_x4` mode 1 | PASS |
| Posted forwarder | `vsim -c rivet_sw_fwd_tb` | PASS |
| Preset, coeff, margin Gen3 | `.\scripts\sim_questa.ps1 smoke_eq_req_gen3_rc_x4 4 1` | PASS |
| Preset, coeff, margin Gen4 | `.\scripts\sim_questa.ps1 smoke_eq_req_gen4_rc_x4 4 1` | PASS |

## Phase 1 UVM build-out (historical)

| Step | Status |
|------|--------|
| PIPE / AXI / cfg_mgmt agents | Done |
| Smokes ×1/×2/×4 idle | Done |
| LTSSM L0 | Done (`ltssm_l0_gen2_x1/x2/x4`) |
| DLLP FC | Done (`smoke_dllp_fc_gen2_x1/x4`) |
| cfg_mgmt | Done (`smoke_cfg_mgmt_gen2_x1/x4`) |
| RQ MemWr / CQ↔CC / RQ↔RC | Done @ ×4 |
| Coverage | Done (grow bins with traffic) |

## QuestaSim (local)

Copy `scripts/local_paths.example.ps1` → `local_paths.ps1`, then run recipes above.

Uses built-in `-L mtiUvm` (match `UVM_HOME` to uvm-1.1d). Lane width is compile-time `+define+RIVET_TB_LANES=N`. DUT mode is `+define+RIVET_TB_MODE=M` (third script argument, default 0 = EP).

| Tool | Version |
|------|---------|
| QuestaSim | 2024.1 (local) |
| UVM | mtiUvm / 1.1d |
| Verilator | _TBD_ |
| Yosys | _TBD_ |

If Questa is not installed: note **UVM deferred — Questa not installed**.

## Spec policy

Do not commit PCIe / PIPE / PG213 / PG239 PDFs. Keep local copies under `specs/` (gitignored).

| Doc | Why |
|-----|-----|
| PG239 | PHY wrapper ports; AMD EQ/assist |
| PIPE **4.4.1** | Classic PIPE Gen1–Gen4 semantics |
| PG213 | User AXI-ST CQ/CC/RQ/RC ([audit](pg213-interface.md)) |
| PCIe Base (Gen2 focus) | LTSSM / DLLP / TLP |

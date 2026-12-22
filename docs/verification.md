# Verification

To install the tools and run these tests on your own machine, start with [verification-setup.md](verification-setup.md).

## Principle

**Verification before features.** Primary DUT is **`rivet_pcie_ctrl`** at PIPE (Questa UVM). Verilator is lint/elaborate; Vivado BFM is complementary. Default elaboration is **Gen2**. Gen3 and Gen4 x4 are closed for EP, RC, USP, and DSP, including Phase 8 config, CplD, directed reset, the posted forwarder, and opt-in equalization. Next is the Gen5 backlog — [gen-evolution.md](gen-evolution.md).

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

`scripts\sim_ltssm_rate.ps1` (Verilator) checks what the LTSSM does when a link does not hold at 5.0 GT/s: back to 2.5 GT/s, Detect only if that fails too, and a Detect.Quiet of at least 1 ms after a Hot Reset at 5.0 GT/s.

`scripts\sim_dll_retry_full.ps1` (Verilator) runs two DLLs against each other with Acks that come late or not at all, until the 16-TLP retry buffer is full, for the 64-, 128- and 256-bit transmitters. A TLP must never pause between its first and last beat, and lost Acks must end in a replay. It covers a fault that needed a slow link partner: the buffer reported full on the first word of its 16th TLP, which cut that TLP off on the wire, and with its Acks lost the transmitter never went idle to replay. A slot is now reserved when a TLP starts, and only new TLPs wait. `smoke_dl_retry_full_gen2_x4` checks the same at the full controller.

Latest RTL result (2026-12-22): 113 of 113 pass. The two newest tests are `smoke_disabled_traffic_gen2_x4` (Link Disable during traffic) and `smoke_cfg_early_gen2_x4` (a configuration read right after link up). The first found a bug: requests queued on RQ before a link down could stay queued and go out on the next link.

Latest gate-level result (2026-12-22): 113 of 113 pass, the same tests as the RTL run, on post-synthesis netlists of every configuration in the default set.

### Board netlist against the PG213 Root Port

`scripts\regr\run_gate.ps1` runs the routed VCU118 image as built by `fpga\vcu118\create_project.cmd bfm_funcsim` and `fpga\vcu118\export_funcsim.cmd` (Gen2 x4, 250 MHz PIPE clock). The PG239 PHY stays a black box in that netlist and the flow drops in its behavioral model. The funcsim XDC sets `DONT_TOUCH` on the PHY cell so its pins keep their RTL meaning. Without it, `opt_design` pushes inverters into the PHY netlist and the model sits in reset. The script refuses a netlist whose PHY has gained a synthesized `lopt` pin.

The test, `rivet_board_test0` in `tb/bfm/pg213_ep/rtl/tests.vh`, runs after the bench's Class A check. It enumerates the endpoint, writes and reads back one DW of BAR0 (32-bit, 64 KiB), and reads the debug page ID at BAR0 + `0x8000`. The bench presses CPU_RESET (SW5) once at power-up, while PERST# is low. The debug page resets only from that button. In the RTL run its registers would otherwise stay X, while FPGA flops, and so the netlist, start at 0.

Latest result (2026-12-22, on the RTL of the strategy sweep below): post-route WNS +0.443 ns, WHS +0.012 ns. Link up to L0, Class A PASS, BAR0 readback `0f96c35a`, debug ID `52495654`, `PASS - Test Completed Successfully`. The Root Port's stock system check also prints two `TEST FAIL` lines: Max Link Speed and Device/Vendor ID. Both compare against the AMD sample endpoint's values, not Rivet's, so they are expected. Class C and D (endpoint-initiated requests) are waived because the lab shell has no bus-master application. UVM and the RTL PG213 flow cover them.

Differences between the simulated board top (`rivet_vcu118_ep_bfm`) and the lab top (`rivet_vcu118_ep`):

| Difference | Simulated | Lab | What it could hide |
|---|---|---|---|
| `LTSSM_TIMER_SCALE` | 500 | 1 | LTSSM timeouts run 500 times faster in simulation. The state sequence is the same, but a timer that is too short or too long in real time shows up only in the lab or in the UVM timer tests |
| `N_TS1_POLLING` | 32 | 1024 | Polling.Active sends fewer TS1s before moving on. A link partner that needs the full 1024 is not exercised here |
| `SPEED_CHANGE_EN` | 0 | 1 | No Gen1-to-Gen2 speed change on the board netlist. The speed change is covered at RTL (UVM Gen2 tests) but not on the routed image |
| PG213 Root Port speed | Gen1 only | Gen2 host | The routed image is exercised at 2.5 GT/s only. Gen2 data rate on the real GT is first seen in the lab |
| PHY | PG239 behavioral model | PG239 netlist and GTY | GT analog behavior, CDR lock, and the real reset sequence are not simulated |
| `DONT_TOUCH` on the PHY cell | set | not set | The lab build may optimize across the PHY boundary. Function is the same; placement and timing differ slightly from the simulated build |
| No SDF | functional only | real delays | Timing is covered by the post-route timing report, not by this simulation |

### Implementation strategy sweep

`fpga/vcu118/sweep_impl.tcl` implements the Gen2 x4 lab image (with the link ILA) with five Vivado strategies from one synthesis. The bar is WNS of at least +0.100 ns and WHS of at least 0 on every strategy, so a hardware build does not depend on one lucky placement.

Latest result (2026-12-22): **meets the bar** on every strategy.

| Strategy | WNS (ns) | TNS (ns) | WHS (ns) | Meets bar |
|---|---|---|---|---|
| Vivado Implementation Defaults | +0.266 | 0 | +0.010 | yes |
| Performance_Explore | +0.218 | 0 | +0.010 | yes |
| Performance_ExtraTimingOpt | +0.217 | 0 | +0.010 | yes |
| Performance_NetDelay_high | +0.278 | 0 | +0.012 | yes |
| Congestion_SpreadLogic_high | +0.214 | 0 | +0.010 | yes |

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

`Congestion_SpreadLogic_high` has the least margin. Repeat the sweep after any RTL change.

The lab bitstream from `impl.cmd`, built from the same RTL, closes with WNS +0.209 ns and WHS +0.012 ns. `fpga/vcu118/debug/check_ltx.tcl` finds every trigger probe in its `.ltx` file, and `write_cfgmem` makes both flash files from it.

CDC and methodology review of the same build: no unwaived critical item.

- `report_cdc` had found 28 critical CDC-7 endpoints: PERST# reached the heartbeat counter and the PIO reset synchronizer through one LUT, as an asynchronous reset. Each clock now has its own two-flop reset synchronizer (`prst_sync_q` in the PIPE clock, `urst_sync_q` in the user clock), and only its output drives asynchronous resets in that clock.
- `report_methodology` lists eight critical warnings. All come from the AMD PG239 PHY's own constraints: TIMING-1 and TIMING-3 for `txoutclk` and `intclk`, and TIMING-54 for its scoped clock groups. They are waived in `fpga/vcu118/constraints/vcu118_waivers.xdc`, each with its reason. The IP's files are not changed.

The top also checks its reset order in simulation (`ifndef SYNTHESIS` in `rivet_vcu118_ep.sv`). The controller's PIPE-side reset input must rise only while the PHY reports ready. The controller must leave reset no sooner than 2 PIPE clock cycles after PERST# rises. It must stay in reset whenever PERST# is low. Synthesis removes the check, so `run_gate.ps1 -Rtl` runs it on the board bench with the top compiled from RTL and the PG239 behavioral PHY (`RIVET_PG239_SIM`).

Latest result (2026-12-22): PASS. The controller leaves reset at 53.3 µs, more than 255 PIPE clock cycles after PERST#. The rest of the run matches the netlist run: L0 at 105.6 µs, Class A, BAR0 readback, and debug ID. A copy of the top with the controller's reset inputs tied high trips all three checks.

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
| PG213 Class A to E | same run: `Class A` to `Class E PASS`, then `PASS - Test Completed Successfully` | PASS |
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
| Perf Gen3 payload sweep | `.\scripts\sim_questa.ps1 perf_rq_sweep_gen3_x4 4 0` | Same sizes after Gen3 L0; 24 Nov 2026 |
| Perf MemWr64 sweep | `.\scripts\sim_questa.ps1 perf_rq_memwr64_gen2_x4 4` | Same sizes, `addr[63:32]=1` (TLP type 0x60) |
| Perf MemRd sweep | `.\scripts\sim_questa.ps1 perf_rq_memrd_gen2_x4 4` | 8× MemRd32 then 8× MemRd64 at 1..1024 DW; CplD payload on RC |
| Perf read latency | `.\scripts\sim_questa.ps1 perf_rq_rc_lat_gen2_x4 4` | 8× RQ MemRd32 → peer CplD → RC; min/avg/max `user_clk` cycles |
| Perf inbound read | `.\scripts\sim_questa.ps1 perf_cq_cc_gen2_x4 4` | 8× peer MemRd32 → CC CplD; 4 payload bytes per completion |
| Perf credit stall | `.\scripts\sim_questa.ps1 perf_credit_stall_gen2_x4 4` | RQ MemRd while sampling `pcie_tfc_nph_av` |

The performance tests print one `PERF tag=...` line. `user_clk` in `rivet_tb_top` is 4 ns, so a full 64-bit beat is 2000 MB/s. The Gen2 x4 symbol data rate used as `pct_gen2x4` is 2000 MB/s. Read latency includes the PIPE peer. The MemWr32 payload sweep is Questa 2024.1 on 22 Nov 2026. MemWr64 and MemRd were re-run on 27 Nov 2026. `rq_rc_lat`, `cq_cc`, and `credit_stall` are the 21 Nov 2026 run, when `user_clk` was 8 ns, and were not re-run. All of them used `vsim -suppress 7061`.

- `rq_memwr`: 64 bytes, 96 cycles, `rq_stall=0`, `mb_s=83.333`, `pct_gen2x4=4.167` (finite-credit peer, 8 ns user clock, not the payload curve)
- `rq_dw1` .. `rq_dw1024` (`perf_rq_sweep_gen2_x4`, 8 TLPs, infinite credits and ACK, 4 ns user clock): `mb_s` 250.000, 500.000, 800.000, 1122.807, 1333.333, 1570.552, 1723.906, 1851.718, 1923.005, 1959.809, 1979.700. `rq_stall` 0, 0, 0, 1, 8, 11, 17, 17, 17, 18, 18. `pct_gen2x4` 12.500, 25.000, 40.000, 56.140, 66.667, 78.528, 86.195, 92.586, 96.150, 97.990, 98.985. 0 errors
- `rq64_dw1` .. `rq64_dw1024` (`perf_rq_memwr64_gen2_x4`, 8 TLPs, 4 ns user clock, 27 Nov 2026): `mb_s` 250.000, 500.000, 800.000, 1142.857, 1454.545, 1684.211, 1828.571, 1910.448, 1954.198, 1976.834, 1988.350. `cycles` 32, 32, 40, 56, 88, 152, 280, 536, 1048, 2072, 4120. `rq_stall=0`, `credit_stall=0`. No `UVM_ERROR` through the last `PERF` line. The ready-hold after the sweep was stopped before the report banner
- `rq_dw1` .. `rq_dw1024` (`perf_rq_sweep_gen3_x4`, 8 TLPs after Gen3 L0, 4 ns user clock, 24 Nov 2026): `mb_s` 250.000, 500.000, 800.000, 1084.746, 1280.000, 1488.372, 1651.613, 1815.603, 1896.296, 1943.074, 1967.339. `cycles` 32, 32, 40, 59, 100, 172, 310, 564, 1080, 2108, 4164. `rq_stall` 0, 0, 0, 3, 12, 20, 30, 28, 32, 36, 44. `pct_gen2x4` 12.500, 25.000, 40.000, 54.237, 64.000, 74.419, 82.581, 90.780, 94.815, 97.154, 98.367. 0 errors. Not re-run on 27 Nov
- `rd64_dw1` .. `rd64_dw1024` (`perf_rq_memrd_gen2_x4`, 8 TLPs, infinite credits, 4 ns user clock, 27 Nov 2026): MemRd64 `mb_s` 88.889, 158.416, 285.714, 444.444, 711.111, 1007.874, 1286.432, 1492.711, 1622.821, 1696.769, 1736.329. `cycles` 90, 101, 112, 144, 180, 254, 398, 686, 1262, 2414, 4718. `rq_stall=0`, `credit_stall=0`, `rc_tlast=8`, `tfc_nph_min=15`. MemRd32 matched from 32 bytes up and differed at 4 bytes (87.912) and 16 bytes (290.909). A later run the same day, after the Gen2 DLL stopped replaying an accepted beat, printed no `UVM_ERROR` through the last `PERF` line. The 8-byte points then had `rc_accept=32`. `mb_s` did not change. The ready-hold was stopped before the report banner
- `rq_rc_lat`: `lat_n=8`, `lat_min=363`, `lat_avg=458`, `lat_max=714` at `user_clk_ns=8.0`
- `cq_cc`: 8 CQ and 8 CC, 32 bytes, 2876 cycles, `mb_s=1.391` at `user_clk_ns=8.0`
- `credit_stall`: `rq_stall=0`, `credit_stall=0`, `tfc_nph_min=4` at `user_clk_ns=8.0`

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

A Gen3 TLP is STP, a 2-byte little-endian DLL length, then the DLL bytes, with no END token, in all four symbol times. The receive gearbox walks those four symbol times and writes two 8-byte RAM words when a cycle carries more than eight frame bytes. Playback toward the DLL is still eight bytes per cycle. The peer sends and counts the same length-prefixed frame, so a payload byte equal to STP, SDP, or END is not a token.

| Gate | Command | Status |
|------|---------|--------|
| L0 at 8 GT/s | `.\scripts\sim_questa.ps1 smoke_gen3_l0_x4 4 0` | PASS |
| RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen3_memwr_x4 4 0` | PASS |
| RQ MemRd + CplD | `.\scripts\sim_questa.ps1 smoke_gen3_cpld_x4 4 0` | PASS |

`perf_rq_memwr64_gen3_x4` and `perf_rq_memrd_gen3_x4` were re-run on 27 Nov 2026. MemWr64 `mb_s` from 4 bytes through 4096 bytes: 333.333, 666.667, 1333.333, 2000.000, 2666.667, 3200.000, 3555.556, 3764.706, 3878.788, 3938.462, 3968.992. `cycles` 24, 24, 24, 32, 48, 80, 144, 272, 528, 1040, 2064. `rq_stall=0`. No `UVM_ERROR` through the last `PERF` line. MemRd64 `mb_s`: 87.912, 172.043, 320.000, 576.577, 914.286, 1462.857, 2081.301, 2639.175, 3029.586, 3271.565, 3407.654. `cycles` 91, 93, 100, 111, 140, 175, 246, 388, 676, 1252, 2404. `UVM_ERROR : 0`, `UVM_FATAL : 0`.

## Phase 5 EP Gen4 (closed 2026-11-25)

Endpoint x4, `GEN=4`, 64-bit pipe. Each row printed `UVM_ERROR : 0` on that date. `smoke_gen4_cpld_x4` also printed `UVM_FATAL : 0` and `rc_match=1`.

A Gen4 block is eight symbols. Gen3 on that elaboration still uses the low four symbols and still drops `rxstart_block == 2'b10`. The frame is the same STP, 2-byte little-endian DLL length, and DLL bytes used at Gen3. The descrambler takes a new seed on the first block after the electrical-idle gap.

| Gate | Command | Status |
|------|---------|--------|
| L0 at 16 GT/s | `.\scripts\sim_questa.ps1 smoke_gen4_l0_x4 4 0` | PASS |
| RQ MemWr32 | `.\scripts\sim_questa.ps1 smoke_gen4_memwr_x4 4 0` | PASS |
| RQ MemRd + CplD | `.\scripts\sim_questa.ps1 smoke_gen4_cpld_x4 4 0` | PASS |
| Perf MemWr64 sweep | `.\scripts\sim_questa.ps1 perf_rq_memwr64_gen4_x4 4 0` | PASS through 4096 B |
| Perf MemRd64 sweep | `.\scripts\sim_questa.ps1 perf_rq_memrd_gen4_x4 4 0` | PASS through 4096 B |

The user port and the DLL beat are 32 bytes at Gen4. `perf_rq_memwr64_gen4_x4` (8 TLPs after Gen4 L0, 4 ns user clock, 27 Nov 2026) printed `mb_s` 888.889, 1777.778, 3555.556, 4923.077, 6095.238, 6918.919, 7420.290, 7699.248, 7846.743, 7846.743, 7922.631. `cycles` 9, 9, 9, 13, 21, 37, 69, 133, 261, 522, 1034. `rq_stall` was 0 through 1024 bytes and 5 at 2048 and 4096 bytes. `credit_stall=0`. No `UVM_ERROR` through the last `PERF` line. The ready-hold after the sweep was stopped before the report banner. From 32 bytes up the burst packs the next descriptor into the last 16 bytes of each TLP. `perf_rq_memrd_gen4_x4` printed MemRd64 `mb_s` 101.266, 205.128, 359.551, 703.297, 1280.000, 2015.748, 3200.000, 4612.613, 5851.429, 6759.076, 7327.370. `cycles` 79, 78, 89, 91, 100, 127, 160, 222, 350, 606, 1118. `rc_tlast=8` at every size. The MemRd64 sweep printed `UVM_ERROR : 0`, `UVM_FATAL : 0`.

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

RC config Type 0/1, one CplD from USP/DSP/RC, Hot Reset, and Link Disable at 8 GT/s and 16 GT/s. The posted forwarder unit test forwards a MemWr and drops config at 64, 128, and 256 bits. Preset search is off unless `eq_search` is forced: EQ0 offers preset 0, then preset 1. Each row printed `UVM_ERROR : 0` and `UVM_FATAL : 0`, except the forwarder, which printed `PASS`.

| Gate | Command | Status |
|------|---------|--------|
| RC config 8 GT/s | `.\scripts\sim_questa.ps1 smoke_gen3_cfg_rc_x4 4 1` | PASS |
| RC config 16 GT/s | `.\scripts\sim_questa.ps1 smoke_gen4_cfg_rc_x4 4 1` | PASS |
| USP/DSP/RC CplD Gen3 | `smoke_gen3_cpld_usp_x4` mode 2, `smoke_gen3_cpld_dsp_x4` mode 3, `smoke_gen3_cpld_rc_x4` mode 1 | PASS |
| USP/DSP/RC CplD Gen4 | `smoke_gen4_cpld_usp_x4` mode 2, `smoke_gen4_cpld_dsp_x4` mode 3, `smoke_gen4_cpld_rc_x4` mode 1 | PASS |
| Hot Reset / Disable Gen3 | `smoke_hot_reset_gen3_x4` mode 0, `smoke_hot_reset_gen3_rc_x4` mode 1, `smoke_disabled_gen3_x4` mode 0, `smoke_disabled_gen3_rc_x4` mode 1 | PASS |
| Hot Reset / Disable Gen4 | `smoke_hot_reset_gen4_x4` mode 0, `smoke_hot_reset_gen4_rc_x4` mode 1, `smoke_disabled_gen4_x4` mode 0, `smoke_disabled_gen4_rc_x4` mode 1 | PASS |
| Posted forwarder | `vsim -c rivet_sw_fwd_tb` | PASS |
| Preset, coeff, margin Gen3 | `.\scripts\sim_questa.ps1 smoke_eq_search_gen3_x4 4 1` | PASS |
| Preset, coeff, margin Gen4 | `.\scripts\sim_questa.ps1 smoke_eq_search_gen4_x4 4 1` | PASS |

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

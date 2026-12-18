# Golden image: implementation plan

**Goal:** make the VCU118 Gen2 x4 Endpoint image ready for its first power-on in a host, as defined by the six gates in [2026-12-18-golden-image.md](2026-12-18-golden-image.md).

**Approach:** first put the existing gate-level flows under version control and make them green, then add the fault tests and the debug visibility the board will need, then check timing margin, and finish with the host script and runbook. Debug logic lives outside `rivet_pcie_ctrl`; the controller only gains one output port of event pulses.

**Design:** [2026-12-18-golden-image.md](2026-12-18-golden-image.md). Read it first; this plan does not repeat its reasoning.

## Global constraints

- Golden image: VCU118, `MODE=EP`, `GEN=2`, `LANES=4`, `SPEED_CHANGE_EN=1`, BAR0 64 KiB.
- Vendor ID `16'h10EE`, device ID `16'hA5E0`, subsystem vendor `16'h10EE`, subsystem ID `16'hA5E0`. Class code stays `24'h120000`.
- Tools: Vivado 2024.2, Questa 2024.1 (UVM 1.1d), Verilator lint.
- No vendor primitives or IP inside `rtl/pcie_ctrl/`. Debug logic does not change controller behavior.
- Generated IP, netlists, simulation libraries, and logs stay under `build/` (gitignored).
- Conventional commits, no tool attribution lines. Commit after each task.
- Every test that is added must fail before the change it covers, where the change is a fix.
- A task is done when its own test and the regression subset named in it pass. The last task reruns everything.

## Review focus

Conditions the design implies that a quick implementation is likely to miss:

1. A TLP replayed after a NAK must reach the user exactly once, not twice. (Task 5 tests check the RC/CQ beat count, not just "a completion arrived".)
2. PERST# asserted in the middle of a multi-beat TLP must not leave the RQ/CC user handshake stuck after reset. (Task 6 checks `tready` recovers and a new write completes.)
3. Debug counters must saturate, not wrap, and reading them must never return a half-updated value across the clock crossing. (Task 8 unit test drives a counter to `32'hFFFF_FFFF` and reads during updates.)
4. The host script must refuse to run if the device is not `10ee:a5e0`, so it cannot write into another card's BAR. (Task 11 test.)
5. Configuration writes to read-only fields (vendor, device, class, capability pointers) must leave them unchanged. (Task 7.)

---

## Task 1: Put the gate-level flows under version control

The runners exist only under the ignored `build/questa_regr/`, and the board-level simulation files are uncommitted.

**Files:**
- Move: `build/questa_regr/run_regr.ps1` → `scripts/regr/run_regr.ps1`
- Move: `build/questa_regr/synth_gate.tcl` → `scripts/regr/synth_gate.tcl`
- Move: `build/questa_regr/run_gate.ps1` → `scripts/regr/run_gate.ps1`
- Commit as they are: `tb/uvm/filelist_gate.f`, `tb/uvm/rivet_tb_top.sv` (gate macros), `fpga/vcu118/create_project.{cmd,tcl}` (`bfm_funcsim` option), `fpga/vcu118/rtl/rivet_vcu118_ep.sv` (new parameters), `fpga/vcu118/rtl/rivet_vcu118_ep_bfm.sv`, `fpga/vcu118/constraints/vcu118_bfm_funcsim.xdc`, `fpga/vcu118/export_funcsim.{cmd,tcl}`, `tb/bfm/pg213_ep/rtl/rivet_pg213_board_impl.sv`
- Modify: `.gitignore` (ignore `tb/bfm/pg213_ep/work_gate/`)
- Modify: `docs/verification.md` (new "Regression" section)

**Steps:**

1. Move the three scripts. In each, change the repository-root computation to `Split-Path -Parent (Split-Path -Parent $PSScriptRoot)` from `scripts/regr/`, and keep every output path under `build/questa_regr/`. `synth_gate.tcl` is found next to the runner (`$PSScriptRoot`), not in `$Out`.
2. Run `scripts\regr\run_regr.ps1 -List`. Expected: the manifest prints the same 78 smoke tests the last gate run used.
3. Run `scripts\regr\run_regr.ps1 -Gen 2 -Lanes 4 -Mode 0 -Test ltssm_l0`. Expected: `RESULT PASS ltssm_l0_gen2_x4`.
4. Run `scripts\regr\run_regr.ps1 -Gate -Gen 2 -Lanes 4 -Mode 0 -Test ltssm_l0`. Expected: `SYNTH PASS` (or cache reuse) and `RESULT PASS`.
5. Document both runners in `docs/verification.md`: what `-Gate` means (post-synthesis out-of-context netlist of `rivet_pcie_ctrl` under the UVM bench) and what `run_gate.ps1` means (implemented VCU118 top under the PG213 Root Port model). State plainly that the UVM gate netlist is post-synthesis, not post-route.
6. Commit: `build(regr): track the RTL and gate-level regression runners`.

## Task 2: Lab vendor and device ID

**Files:**
- Modify: `rtl/pcie_ctrl/rivet_pkg.sv` (`RIVET_CFG_VENDOR_ID`, `RIVET_CFG_DEVICE_ID`, `RIVET_CFG_SUBSYS_VEN`, `RIVET_CFG_SUBSYS_ID`)
- Modify: `tb/uvm/tests/smoke_cfg_mgmt_gen2_x4.svh` (add the check below)

**Steps:**

1. In `smoke_cfg_mgmt_gen2_x4`, read config DW0 and DW11 through `cfg_mgmt` and check `DW0 == 32'hA5E0_10EE` and `DW11 == 32'hA5E0_10EE`.
2. Run `scripts\sim_questa.ps1 smoke_cfg_mgmt_gen2_x4 4`. Expected: `UVM_ERROR` from the new check.
3. Set the four constants to the values in Global constraints.
4. Run the test again (expected `UVM_ERROR : 0`), `scripts\sim_tl_cfg.ps1` (expected PASS), and `scripts\sim_bfm_pg213.ps1 -Dut rivet` (expected Class A and Class C PASS). If the PG213 Root Port test application compares the Endpoint's IDs against fixed values, update that comparison in `tb/bfm/pg213_ep` and say so in the commit.
5. Commit: `feat(cfg): report the lab vendor and device ID 10ee:a5e0`.

## Task 3: Fix the gate-only companion failure

`smoke_companion_gen2_x4` passes on RTL and ends at gate level with `UVM_FATAL ... rivet_companion_vseq.svh(198) ... Peer did not inject CplD TLP`.

**Files:** to be found. Likely candidates: `tb/uvm/seq/rivet_companion_vseq.svh`, `tb/uvm/rivet_tb_top.sv` (hierarchical probes that change name in the netlist), or the controller itself.

**Steps:**

1. Reproduce: `scripts\regr\run_regr.ps1 -Gate -Gen 2 -Lanes 4 -Mode 0 -Test companion`. Expected: the fatal above.
2. Find the root cause before changing anything: compare the RTL and gate waveforms for the signal the sequence waits on before line 198. Write down whether the difference is in the bench (a probe or a timing assumption) or in the design (an X, a reset, or a synthesis mismatch).
3. If the design is at fault: add a UVM or smoke test that fails on RTL for the same reason, if one can be written, then fix the RTL. If the bench is at fault: fix the bench so it observes the same behavior through ports instead of internal names.
4. Run `scripts\regr\run_regr.ps1 -Gate` (all 78) and `scripts\regr\run_regr.ps1` (RTL, all 78). Expected: `SUMMARY pass=78 fail=0` for both.
5. Commit with the root cause in the message body.

## Task 4: Board netlist against the Root Port model

**Files:**
- Modify (if needed): `scripts/regr/run_gate.ps1`, `fpga/vcu118/export_funcsim.tcl`
- Modify: `docs/verification.md` (result and differences table)

**Steps:**

1. Build: `fpga\vcu118\create_project.cmd bfm_funcsim`, then `fpga\vcu118\export_funcsim.cmd`. Expected: `fpga/vcu118/build/bfm_funcsim/sim/rivet_vcu118_ep_bfm_funcsim.v` exists.
2. Run `scripts\regr\run_gate.ps1`. Expected: the PG213 Root Port test reports link up, enumeration, and Class A and Class C PASS, with zero errors. Enumeration right after link-up covers the design's "configuration reads as soon as the link comes up".
3. If it fails, debug it like Task 3: root cause first, test second, fix third.
4. Add to `docs/verification.md` a table of every difference between `rivet_vcu118_ep_bfm` and the lab top (today: `LTSSM_TIMER_SCALE`, `N_TS1_POLLING`, `SPEED_CHANGE_EN=0`, and the PG213 model being Gen1-capped), and why each one does not hide a lab failure or what it could hide.
5. Commit: `test(bfm): pass the implemented VCU118 top against the PG213 root port`.

## Task 5: Data link fault injection

The UVM link partner (`rivet_pipe_ltssm_peer`) can inject Recovery, Hot Reset, Disable, and RxStatus errors, but not data link faults.

**Files:**
- Modify: `tb/uvm/agents/rivet_pipe_ltssm_peer.svh`
- Create: `tb/uvm/tests/smoke_dl_lcrc_err_gen2_x4.svh`, `smoke_dl_seq_dup_gen2_x4.svh`, `smoke_dl_nak_rx_gen2_x4.svh`, `smoke_dl_ack_lost_gen2_x4.svh`
- Modify: `tb/uvm/rivet_uvm_pkg.sv`, `scripts/regr/run_regr.ps1` (manifest)

**Interfaces (produced):** new one-shot `uvm_config_db#(bit)` knobs read by the peer, in the same style as `peer_recovery_go` (the peer clears each knob when it acts):

| Knob | Peer behavior |
|---|---|
| `peer_lcrc_bad_go` | Next TLP the peer sends carries an inverted LCRC. When the DUT NAKs it, the peer resends it with a correct LCRC |
| `peer_seq_dup_go` | Next TLP the peer sends reuses the previous sequence number (a duplicate) |
| `peer_nak_go` | Peer answers the next DUT TLP with a NAK for the sequence before it, instead of an ACK |
| `peer_ack_drop_n` (`int unsigned`) | Peer withholds its next N ACKs |

**Steps:**

1. Write `smoke_dl_lcrc_err_gen2_x4`: after L0, set `peer_lcrc_bad_go`, then `peer_cpld_go` for an outstanding RQ MemRd. Check: the DLLP monitor sees one NAK from the DUT; RC delivers exactly one completion with the expected data (`rc_tlast` count is 1).
2. Write `smoke_dl_seq_dup_gen2_x4`: the duplicate TLP is ACKed and dropped; CQ sees exactly one request.
3. Write `smoke_dl_nak_rx_gen2_x4`: DUT sends an RQ MemWr; the peer NAKs it; the peer then receives the same TLP again with the same sequence number; the user port sees one write accepted.
4. Write `smoke_dl_ack_lost_gen2_x4`: `peer_ack_drop_n = 4` during an RQ MemWr burst. Check: the DUT replays on timer expiry (peer sees a repeated sequence number); with `peer_ack_drop_n` larger than `REPLAY_NUM_LIMIT` (3) replays, the DUT enters Recovery and returns to L0 and the burst still completes.
5. Run the four tests. Expected: each fails, at a check, before the peer knobs exist.
6. Add the peer knobs. The peer's resend in `peer_lcrc_bad_go` and its NAK in `peer_nak_go` reuse its existing TLP and DLLP builders.
7. Run the four tests (expected `UVM_ERROR : 0`, `UVM_FATAL : 0`) and `scripts\regr\run_regr.ps1 -Gen 2` (expected no new failures). Then run the four with `-Gate`.
8. Any DUT failure found here is a real bug: fix it in its own commit with the test that exposed it.
9. Commit: `test(uvm): inject LCRC, sequence, NAK, and lost-ACK faults`.

## Task 6: Link disruption during traffic

**Files:**
- Modify: `rtl/interfaces/rivet_link_status_if.sv` (add `logic perst_assert`, default 0)
- Modify: `tb/uvm/rivet_tb_top.sv` (controller `preset_n` and `user_resetn` are low while `status_if.perst_assert` is 1)
- Create: `tb/uvm/tests/smoke_perst_traffic_gen2_x4.svh`, `smoke_recovery_traffic_gen2_x4.svh`, `smoke_hot_reset_traffic_gen2_x4.svh`

**Steps:**

1. `smoke_perst_traffic_gen2_x4`: start a 64-DW RQ MemWr, assert `perst_assert` for 2 µs while it is mid-packet, release. Check: link returns to L0; RQ `tready` returns; a second MemWr after L0 reaches the peer intact.
2. `smoke_recovery_traffic_gen2_x4`: run an 8-TLP MemWr burst and set `peer_recovery_go` during it. Check: L0 again, all 8 TLPs reach the peer, each exactly once and in order.
3. `smoke_hot_reset_traffic_gen2_x4`: same burst, peer sets `peer_hot_reset_go`. Check: link retrains, `cfg_mgmt` reads of DW0 still return `32'hA5E0_10EE`, a new MemWr after L0 completes.
4. Run them (record which fail), fix any DUT bug in its own commit, rerun with and without `-Gate`.
5. Commit: `test(uvm): disrupt the link during traffic`.

## Task 7: Configuration space walk

**Files:**
- Create: `tb/uvm/seq/rivet_cfg_walk_seq.svh`, `tb/uvm/tests/smoke_cfg_walk_gen2_x4.svh`

**Checks, through `cfg_mgmt`, in the order Linux enumeration does them:**

- DW0 is `32'hA5E0_10EE`. Header type (DW3[23:16]) is `8'h00`. Class (DW2[31:8]) is `24'h120000`.
- Status bit 4 (capabilities list) is set. The chain from `0x34` visits each capability once, ends with next pointer `0x00` within 48 hops, every pointer is DW-aligned and `>= 0x40`, and the IDs found include `0x01` (PM), `0x05` (MSI), `0x10` (PCI Express), and `0x11` (MSI-X).
- The extended chain from `0x100` ends with next offset `0x000` within 64 hops, or the header at `0x100` is `32'h0`.
- Writing `32'hFFFF_FFFF` to DW0, DW2, and to `0x34` leaves them unchanged.
- BAR0 sizing: write `32'hFFFF_FFFF`, read back `32'hFFFF_0000` (low bits as the BAR type requires); BAR1 to BAR5 read back `32'h0` after the same write; restoring the original BAR0 value reads back.

**Steps:** write the sequence and test; run (`scripts\sim_questa.ps1 smoke_cfg_walk_gen2_x4 4`); any failure is a configuration-space bug to fix in its own commit; rerun RTL and gate; commit `test(uvm): walk configuration space as an OS does`.

## Task 8: Debug register page

**Files:**
- Modify: `rtl/pcie_ctrl/dll/rivet_dll.sv`, `rtl/pcie_ctrl/rivet_pcie_ctrl.sv` (new output port)
- Create: `fpga/common/rivet_dbg_regs.sv`, `tb/fpga/rivet_dbg_regs_tb.sv`, `scripts/sim_dbg_regs.ps1`
- Modify: `rtl/pcie_ctrl/tl/rivet_tl_pio_app.sv`, `fpga/vcu118/rtl/rivet_vcu118_ep.sv`, `fpga/vcu118/create_project.tcl` (add the new file and the `BUILD_ID` / `BUILD_DATE` generics)

**Interfaces (produced):**

- `rivet_pcie_ctrl` output `dbg_dl_event_o[4:0]`, one-`pclk` pulses: `[0]` LCRC error on a received TLP, `[1]` NAK sent, `[2]` NAK received, `[3]` replay started, `[4]` `REPLAY_NUM` rollover (retrain request). Unconnected everywhere except the VCU118 shell.
- `rivet_dbg_regs #(parameter logic [31:0] BUILD_ID, parameter logic [31:0] BUILD_DATE)`, ports: `pclk_i`, `prst_ni`, `ltssm_i[5:0]`, `link_up_i`, `rate_i[2:0]`, `rxstatus_i[3*4-1:0]`, `rxvalid_i[3:0]`, `dl_event_i[4:0]`; `uclk_i`, `urst_ni`, `rd_addr_i[5:0]` (DW index in the page), `rd_req_i`, `rd_data_o[31:0]`, `rd_valid_o`, `clr_i`.
- `rivet_tl_pio_app` gains parameter `DBG_EN` (default 0) and ports `dbg_rd_req_o`, `dbg_rd_addr_o[5:0]`, `dbg_rd_data_i[31:0]`, `dbg_rd_valid_i`, `dbg_clr_o`. With `DBG_EN=1`, BAR0 byte offsets `0x8000`–`0x80FF` go to the debug page; everything else behaves as today.

**Register map (BAR0 byte offset, all 32-bit, read-only unless noted):**

| Offset | Name | Contents |
|---|---|---|
| `0x8000` | `ID` | `32'h5249_5654` ("RIVT") |
| `0x8004` | `BUILD_ID` | First 8 hex digits of the git commit the image was built from |
| `0x8008` | `BUILD_DATE` | `32'hYYYYMMDD` in BCD |
| `0x800C` | `LINK` | `[5:0]` LTSSM state, `[8]` link up, `[11:9]` PIPE rate |
| `0x8010` | `LTSSM_HIST0` | Last four distinct LTSSM states, newest in `[7:0]` |
| `0x8014` | `LTSSM_HIST1` | The four before those |
| `0x8018` | `CNT_RECOVERY` | Entries into Recovery.RcvrLock |
| `0x801C` | `CNT_RXERR` | Cycles with `rxvalid` and RxStatus `3'b100`–`3'b111` on any lane |
| `0x8020` | `CNT_LCRC_ERR` | `dl_event[0]` |
| `0x8024` | `CNT_NAK_TX` | `dl_event[1]` |
| `0x8028` | `CNT_NAK_RX` | `dl_event[2]` |
| `0x802C` | `CNT_REPLAY` | `dl_event[3]` |
| `0x8030` | `CNT_REPLAY_ROLL` | `dl_event[4]` |
| `0x8034` | `CNT_LINK_DOWN` | Falling edges of link up |
| `0x803C` | `CLEAR` | Write any value: clear all counters and history |

Counters are 32-bit and saturate. Counters and history live in `pclk`; a read request crosses to `pclk` with `cc_cdc_2phase`, the `pclk` side copies all registers into a shadow bank in one cycle and acknowledges, and the read returns the shadow value, so one read never mixes two updates.

**Steps:**

1. Write `rivet_dbg_regs_tb`: drive each input, read every register, and check: `ID`, history order after the sequence Detect → Polling → Configuration → L0 → Recovery → L0, each counter increments by one per pulse, a counter preset (through a `force`) to `32'hFFFF_FFFE` reads `32'hFFFF_FFFF` after three pulses, `CLEAR` zeroes all counters, and reads issued every cycle while counters change on every `pclk` never return a value lower than the previous read.
2. Run `scripts\sim_dbg_regs.ps1`. Expected: compile failure (module missing).
3. Implement `rivet_dbg_regs` and the `rivet_dll` event pulses (taken from the existing NAK decision in `rivet_dll_tlp_rx`, NAK receive in the DLLP receiver, `rep_start`, and the `REPLAY_NUM_LIMIT` comparison at `rivet_dll.sv` around lines 208–216).
4. Run the unit test (expected `PASS`), `scripts\lint.ps1` (expected `PASS`), and the Task 5 tests with a check added that the DUT's `dbg_dl_event_o` pulsed for each injected fault (expected `UVM_ERROR : 0`).
5. Add the `DBG_EN` decode to `rivet_tl_pio_app`; extend `tb/smoke/rivet_tl_cq_cc_tb.sv` (or `rivet_ep_dual_app_tb.sv`) with one MemRd to `0x8000` returning `32'h5249_5654` and one MemRd below `0x8000` returning RAM data.
6. Wire it in `rivet_vcu118_ep` with `DBG_EN=1`. `create_project.tcl` passes `BUILD_ID` from `git rev-parse --short=8 HEAD` and `BUILD_DATE` from the build date.
7. Run `scripts\regr\run_regr.ps1` and `-Gate` (expected all pass) and `scripts\regr\run_gate.ps1` with a BAR0 read of `0x8000` added to the Root Port test application (expected `32'h5249_5654`).
8. Commit: `feat(fpga): add a BAR0 debug register page to the VCU118 image`.

## Task 9: ILA and saved triggers

**Files:**
- Modify: `fpga/vcu118/create_project.tcl` (create `ila_link` IP), `fpga/vcu118/rtl/rivet_vcu118_ep.sv` (parameter `ILA_EN`, default 1; `rivet_vcu118_ep_bfm` sets 0)
- Create: `fpga/vcu118/debug/trig_stuck_polling.tcl`, `trig_stuck_config.tcl`, `trig_recovery_loop.tcl`, `trig_link_drop.tcl`

**ILA:** clock `pipe_clk`, depth 8192, probes: LTSSM state (6), link up (1), PIPE rate (3), RxStatus (12), RxValid (4), RxElecIdle (4), PhyStatus (4), `dbg_dl_event_o` (5). Comparators: equality on LTSSM state, rising edge on the event and link-up probes.

**Triggers:** stuck in Polling (LTSSM in `6'h02`–`6'h04` and a 24-bit counter of cycles in that range reaching its limit; add the counter as an extra probe), stuck in Configuration (same, `6'h05`–`6'h0A`), Recovery loop (`CNT_RECOVERY` bit 4 rising), link drop (link up falling).

**Steps:**

1. Generate and implement the Gen2 project. Expected: `report_debug_core` lists `ila_link` with the probe widths above; timing still met (Task 10 measures margin).
2. Each trigger script sets probe compares with `set_property TRIGGER_COMPARE_VALUE` on `hw_ila_1`, to be sourced in the Vivado hardware manager after programming. Each script first checks that every probe name it uses exists in the generated `.ltx` file and stops with a clear message if one is missing; run that check in batch mode against the new `.ltx`. Expected: no missing probes.
3. Commit: `feat(fpga): add a link ILA and saved triggers to the VCU118 image`.

## Task 10: Timing margin and implementation health

**Files:**
- Create: `fpga/vcu118/sweep_impl.tcl`, `fpga/vcu118/constraints/vcu118_waivers.xdc`
- Modify: `fpga/vcu118/rtl/rivet_vcu118_ep.sv` (simulation-only reset-order assertion)

**Steps:**

1. `sweep_impl.tcl` implements the Gen2 project with five strategies (`Vivado Implementation Defaults`, `Performance_Explore`, `Performance_ExtraTimingOpt`, `Performance_NetDelay_high`, `Congestion_SpreadLogic_high`) and writes `build/impl_sweep.csv` with WNS, TNS, WHS, and THS per strategy.
2. Pass condition: every strategy meets WNS `>= +0.100 ns` and WHS `>= 0`. If one does not, stop and report the failing paths (`report_timing_summary -max_paths 20`); fixing them is a follow-up task with its own review.
3. Run `report_cdc -severity {Critical}` and `report_methodology`. Every critical item is either fixed or waived in `vcu118_waivers.xdc` with a comment explaining why it is safe. Expected end state: zero unwaived critical items.
4. Add an `ifndef SYNTHESIS` assertion in `rivet_vcu118_ep`: the controller's `preset_n` does not rise before the PHY reports ready, and does not rise within 2 `pipe_clk` cycles of `pcie_perst_n` rising. Run `scripts\regr\run_gate.ps1`; expected no assertion failure.
5. Record the sweep table in `docs/verification.md`. Commit: `build(vcu118): sweep implementation strategies and review CDC`.

## Task 11: Host script

**Files:**
- Create: `tools/rivet_host.py`, `tools/test_rivet_host.py`

**Interfaces:**
- `rivet_host.py [--bdf 0000:01:00.0] info | memtest | clear`. Without `--bdf`, it searches `/sys/bus/pci/devices/*/vendor` and `/device` for `0x10ee` / `0xa5e0` and stops if it finds zero or more than one.
- It maps `resource0` with `mmap`, and before touching it checks the vendor and device files of that BDF (review focus item 4).
- `info` prints every debug register by name, LTSSM states by name.
- `memtest` writes and reads back the 1 KiB PIO memory at BAR0 offset 0 with: all zeros, all ones, walking ones per DW, and address-as-data. Prints the first mismatch and exits nonzero on failure.
- `clear` writes `CLEAR`.
- Python 3.8 or newer, standard library only.

**Steps:**

1. Write `test_rivet_host.py` (`unittest`): build a fake sysfs tree in a temporary directory with a regular file standing in for `resource0`; check device discovery (one match, zero matches, two matches), refusal when vendor or device do not match, `info` decoding of a known register image, and `memtest` passing on the fake file and reporting the injected mismatch when one byte is altered between write and read (through a hook in the test).
2. Run `python -m unittest tools/test_rivet_host.py`. Expected: import error.
3. Implement `rivet_host.py`; the sysfs root is a module-level variable the test overrides.
4. Run the tests. Expected: `OK`. (This machine has no Python; run on any machine with Python 3.8 or newer.)
5. Commit: `feat(tools): add a host script for BAR0 and the debug page`.

## Task 12: Bring-up runbook and readiness review

**Files:**
- Create: `docs/bring-up.md`
- Modify: `docs/verification.md`, `docs/roadmap.md`, `docs/design/2026-12-18-golden-image.md` (status), `README.md` (link the runbook)

**Steps:**

1. Write `docs/bring-up.md`: equipment (VCU118, Linux host with a free x4 or wider slot, JTAG cable, Vivado 2024.2 hardware manager); build; first power-on with JTAG programming after host boot and `echo 1 > /sys/bus/pci/rescan`; expected LEDs at each step; `lspci -d 10ee:a5e0 -vvv` and what to look for (`LnkSta: Speed 5GT/s, Width x4`); `rivet_host.py info` and `memtest`; the second loading method (configuration flash, and why it must finish before the host enumerates); a failure tree from each symptom (no LEDs, stuck LTSSM state, link up but not enumerated, enumerated at x1 or 2.5 GT/s, BAR0 errors) to the ILA trigger and debug registers to capture.
2. Rerun everything: `scripts\lint.ps1`, `scripts\regr\run_regr.ps1`, `scripts\regr\run_regr.ps1 -Gate`, `scripts\regr\run_gate.ps1`, `fpga\vcu118\sweep_impl.tcl`, `python -m unittest tools/test_rivet_host.py`. Expected: all pass, with the counts recorded in `docs/verification.md`.
3. Mark the six gates in the design note as met, each with the command that shows it.
4. Commit: `docs: add the bring-up runbook and close the golden-image gates`. Tag `golden-vcu118-gen2-rc1` locally (not pushed).

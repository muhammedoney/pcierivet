# Golden image: first hardware bring-up

**Status:** approved 2026-12-18; all six gates met 2026-12-22, and again 2026-12-23 after the fixes from the final review (see [Gate evidence](#gate-evidence)). Not yet run on a board. Implementation plan: [2026-12-18-golden-image-plan.md](2026-12-18-golden-image-plan.md).

## Intent

When a board arrives, the first image should come up on a real host on the first day. If it does not, the image itself should say why. Rivet has only ever run in simulation, so this milestone moves effort from features to the gap between simulation and silicon: the netlist that is actually built, the host's behavior, and visibility into the link.

## Approaches considered

| Approach | Trade-off | Decision |
|---|---|---|
| **One golden image first** | One configuration made as solid as possible, then ported. Slower to cover every board and speed | **Chosen** |
| Both AMD boards in parallel, Gen2 and Gen4 | Wider coverage, but splits effort and keeps the VMK180 reset problem on the critical path | Rejected |
| Simulation stress first | Finds protocol bugs, but does nothing for board, timing, or host issues | Folded into this plan as one gate |

## The image

| Item | Choice | Why |
|---|---|---|
| Board | VCU118 (XCVU9P) | Slot PERST# is wired to the fabric, and the Gen2 and Gen4 builds already close timing |
| Link | Gen2 x4 Endpoint, speed change enabled (trains at Gen1, then moves to Gen2) | Gen2 is the simplest rate and the most likely to train first. Gen1 fallback stays available |
| Application | BAR0 memory (`rivet_tl_pio_app`) plus a debug register page in BAR0 | Lets a host prove config and memory paths and read the link's health |
| Host | Linux x86 with a free x4-or-wider slot | `lspci`, `setpci`, and sysfs BAR access need no custom driver |

Gen4, the VMK180, and the other port roles follow once this image is proven. They reuse every tool built here.

## Gates

Each gate must pass before the image is called ready. They run in order; a later gate does not excuse an earlier one.

### G1. The built netlist passes the tests

The design that reaches the board is the post-implementation netlist, not the RTL.

- **UVM at gate level:** the existing gate regression (post-implementation `rivet_pcie_ctrl` netlist under the UVM bench) passes every test. Today 77 of 78 pass; `smoke_companion_gen2_x4` ends in a UVM fatal at gate level only. That difference is the first thing to explain and fix.
- **Board netlist against a real root port model:** the full VCU118 top, implemented, simulated against the AMD PG213 Root Port model over the serial lanes, completes enumeration and BAR0 reads and writes (PG213 example Classes A and C). The simulation variant shortens LTSSM timers and may disable speed change to finish in reasonable time; every such difference from the lab image is listed next to the result.

### G2. The link survives what real hardware does

Directed UVM tests, on RTL and at gate level, for conditions a real link produces and the current tests barely touch:

- Received TLPs with bad LCRC and bad sequence numbers: the controller NAKs, the partner replays, traffic completes.
- Lost ACKs: the replay timer fires and the controller replays.
- Receiver errors and lost symbol lock in L0: the link goes through Recovery and returns to L0 with traffic intact.
- PERST# asserted during traffic, then released: the controller returns to Detect and retrains cleanly.
- Hot Reset from the host and a link-disable/re-enable cycle with traffic before and after.
- Configuration reads arriving as soon as the link comes up.

### G3. The image reports its own state

- **Debug register page in BAR0** (a fixed offset above the memory): build ID and date, current and last eight LTSSM states, link speed and width, and sticky counters for Recovery entries, receiver errors, LCRC failures, NAKs sent and received, replays, and link-down events. A host can read it with no special tools.
- **ILA** in the image, attached to LTSSM state, PIPE RX status and electrical idle per lane, link-up, the DLL state, and the ACK/NAK and replay strobes. Trigger setups for the common failures (stuck in Polling, stuck in Configuration, Recovery loop, link drops after L0) are saved with the project.
- LEDs keep their current meaning.

### G4. Timing and implementation are healthy

- Timing is met with margin across several implementation runs (different strategies or placement seeds), not just one run with a few picoseconds to spare.
- Vivado's clock-domain-crossing report shows no unsafe crossings, and the methodology checks have no critical warnings that are not understood and recorded.
- Reset release order is checked: the PHY clock is stable before the controller leaves reset, and PERST# is synchronized.

### G5. A host will accept the card

- Vendor ID, device ID, class code, and BAR size are chosen on purpose (see Decisions below).
- A UVM test walks the configuration space the way Linux does: capability list and extended capability list are well-formed and terminate, read-only fields do not change on write, BAR sizing returns the expected mask.
- Loading procedure: the runbook's first method is JTAG programming after the host has booted, then a PCI rescan. Loading from on-board flash at power-up, which must finish before the host enumerates, is documented as the second method.

### G6. A runbook exists

`docs/bring-up.md`: equipment, build and programming steps, the expected LED and ILA observations at each stage, and a failure tree from symptom to likely cause to what to capture. A small host script (Python, sysfs BAR access) runs BAR0 read/write patterns and prints the debug page.

## Gate evidence

**All six gates were met on 2026-12-22**, and again on 2026-12-23 after the final review's fixes to the data link layer, the descrambler and the LTSSM, with the differences in the last column. Each row is what was run, with its command. Results and numbers are in [verification.md](../verification.md). Nothing here was run on a board.

| Gate | Evidence | Command | Differs from the gate as written |
|---|---|---|---|
| G1 | UVM suite on the controller netlist; routed VCU118 top against the PG213 Root Port | `scripts\regr\run_regr.ps1 -Gate`; `scripts\regr\run_gate.ps1` | The UVM suite runs on the post-synthesis netlist, not post-implementation; only the board top is post-route. The board bench runs Class A plus BAR0 and the debug ID, not Class C, because the image has no bus master. The RTL endpoint bench runs Class C |
| G2 | Bad LCRC and sequence (`smoke_dl_lcrc_err`, `smoke_dl_seq_dup`), lost ACK (`smoke_dl_ack_lost`, `smoke_dl_replay_roll`, `smoke_dl_retry_full`), receiver errors and Recovery (`smoke_rxstatus_err`, `smoke_recovery_traffic`), PERST#, Hot Reset and Link Disable during traffic (`smoke_perst_traffic`, `smoke_hot_reset_traffic`, `smoke_disabled_traffic`), configuration read right after link up (`smoke_cfg_early`); all `_gen2_x4` | `scripts\regr\run_regr.ps1`, then again with `-Gate` | None |
| G3 | Debug page, ILA probes and triggers in the image | `scripts\sim_dbg_regs.ps1`, `scripts\sim_ltssm_dwell.ps1`, `fpga/vcu118/debug/check_ltx.tcl` | The ILA itself is not simulated; its probe file is checked against the trigger setups |
| G4 | Five strategies with timing, CDC and methodology checks; reset release order | `fpga/vcu118/sweep_impl.tcl`; `scripts\regr\run_gate.ps1 -Rtl` | None |
| G5 | Lab IDs; enumeration walk (`smoke_cfg_walk_gen2_x4`); JTAG and flash loading | `scripts\regr\run_regr.ps1 -Test cfg_walk`; [bring-up.md](../bring-up.md) | Flash files are generated, but loading from flash is untested until a board is available |
| G6 | Runbook and host script | [bring-up.md](../bring-up.md); `python3 -m unittest tools/test_rivet_host.py` | The host script is tested against a simulated BAR, not a card |

## Non-goals

- Gen3 or Gen4 on hardware, the VMK180, or Intel boards in this milestone.
- DMA, multiple functions, or root-port mode on hardware.
- New protocol features.

## Anti-goals

- An image that differs from what was simulated in ways nobody wrote down.
- Debug logic that changes how the controller behaves.
- A protocol fix without a test that fails first.

## Constraints

- No board yet: every gate above is checked in simulation or in Vivado reports.
- Tools: Vivado 2024.2, Questa 2024.1. Vendor IP, generated netlists, and simulation libraries stay out of the repository.
- Gate-level regression runs locally; its runner and results are not yet in version control and should be brought in as part of G1.

## Known issues found while planning

- VMK180: slot PERST# reaches only the processing system (MIO38); the image uses a push button instead. This must be solved before that board is a golden-image target.
- VMK180: the Gen4 build script looks for a `.bit` file, but Versal produces a `.pdi`, so the Gen4 image is probably not copied to its documented location.
- Gen4 VCU118 timing closed at +19 ps; the Gen2 image's margin has not been re-measured since the late-November pipeline changes.

## Decisions

**Vendor ID (2026-12-18).** The image reports the AMD/Xilinx vendor ID `0x10EE` with device ID `0xA5E0`, for lab use only. The PCI ID database lists no `0x10EE` device in `0xA000`–`0xAFFF`, so it does not collide with a listed product. Subsystem vendor and subsystem ID are the same pair. The previous `0x1EE0` does not appear in the PCI ID database as a vendor.

## Left to the implementer

Exact debug register map, ILA probe widths and depths, which implementation strategies to sweep, and the host script's command-line shape.

# PG213 EP example — BFM side-path (stage 3)

Vivado **UltraScale+ PCIe Integrated Block (PG213)** example with stock **Root Port model** + usrapp PIO, and optional **Rivet EP+PG239** swap.

Local copy (gitignored): `third_party/xilinx_ip/pcie4_uscale_plus_0_ex/` — refresh via `.\scripts\sync_xilinx_examples.ps1`.

`scripts/gen_pg213_speed.tcl` generates the same example at 8.0 GT/s (`gen3`) and 16.0 GT/s (`gen4`), x4, with Questa scripts, under `$HOME/vivado` or `RIVET_VIVADO_OUT`. Both stock examples train and pass their link checks. The Rivet bench below uses the 8.0 GT/s one with `-Gen 3`, which does not pass yet; see [docs/mac.md](../../../docs/mac.md#data-stream-at-80-and-160-gts) for what Rivet needs first.

## Topology

### Stock (`-Dut stock`)

```text
  RP model (xilinx_pcie_uscale_rp + usrapp_*)     EP (xilinx_pcie4_uscale_ep)
        │  serial ×N                                      │
        │◄───────────────────────────────────────────────►│
        │                                           pcie4_uscale_plus_0 (PG213)
        │                                           + pcie_app_uscale / PIO
        └─ cfg / mem R/W tests (pio_writeReadBack_…)
```

### Rivet (`-Dut rivet`) — current bring-up target

Soft Rivet RC is **not** used. Partner is the **PG213 RP BFM**:

```text
  RP = xilinx_pcie4_uscale_rp (+ usrapp_*)     EP = rivet_pg213_ep_swap
        │                                            │
        │◄──────────── serial ×N (N=1/2/4) ─────────►│
        │                                            │  rivet_pcie_ctrl (GEN=2, or 3 with -Gen 3)
        │                                            │       ──PIPE── PG239 (PHY fixed ×4)
        │                                            │         ▲
        │                                            │         └── CQ/CC/RQ/RC + cfg_mgmt (dual_app)
```

Board module name is `board` and RP instance is `RP` (usrapp hierarchical refs).

## How to run

### Prerequisites

Questa + Vivado `compile_simlib`. In `scripts/local_paths.ps1`:

```powershell
$env:RIVET_PG213_EX = "...\pcie4_uscale_plus_0_ex"
$env:RIVET_PG239_EX = "...\pcie_phy_0_ex"          # Rivet DUT only
$env:RIVET_QUESTA_SIMLIB = "...\compile_simlib\questa"
```

`-Gen 3` uses two other trees, made by `scripts/gen_pg213_speed.tcl` (`gen3`) and `scripts/gen_pg239_speed.tcl`. The script looks for them under `$HOME\vivado`; if they are somewhere else, set `RIVET_PG213_GEN3_EX` and `RIVET_PG239_GEN3_EX`.

### Stock PG213 (RP ↔ Xilinx EP)

```powershell
.\scripts\sim_bfm_pg213.ps1 -Dut stock
```

### Rivet EP under PG213 RP

```powershell
.\scripts\sim_bfm_pg213.ps1 -Dut rivet
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Lanes 1   # x1
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Lanes 2   # x2
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Lanes 4   # x4 (default)
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Lanes 4 -Reverse   # pairs 0-3 and 1-2
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Lanes 2 -Reverse   # pairs 0-1 swapped
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Gen 1     # stay at 2.5 GT/s (default: change to 5.0 GT/s)
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Gen 3     # change to 8.0 GT/s (fails today, see below)
# stepwise:
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Step compile
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Step elaborate
.\scripts\sim_bfm_pg213.ps1 -Dut rivet -Step simulate
```

Work dir: `tb/bfm/pg213_ep/work/`, or `work_gen1/` and `work_gen3/` with `-Gen 1` and `-Gen 3`.

| Token in `simulate.log` | Script result |
|-------------------------|---------------|
| `Class A+C+E` / `Class E PASS` | PASS (Gen2 or Gen1 ×N + MemWr/MemRd app) |
| `Test FAIL ---` / `Rivet FAIL` / `FAIL - Test FAILED` | FAIL (Root Port read-back check) |
| `Class A PASS` / `Class A+C` / `PIO 1DW` | PASS (BAR0 Mem32; Class C = EP RQ MemWr) |
| `Class A FAIL` / `PIO 1DW incomplete` | FAIL |
| `Cfg Vendor/Device incomplete` | FAIL (link trained, Cfg path not closed) |
| `TIMEOUT` / Detect loop | FAIL |

A PASS also needs `PASS - Test Completed Successfully` from the Root Port test
program. `TEST FAIL` in capitals is the example's system check against its own
endpoint's Device ID, and at `-Gen 1` its Max Link Speed; Rivet differs, so it is expected.

## Traffic classes (Questa RC↔EP apps)

| Class | Meaning | Status |
|-------|---------|--------|
| A | RP Cfg + BAR0 MemWr/Rd 1 DW | PASS |
| B | Multi-DW BAR0 PIO | **PASS** via board CQ inject (usrapp 1DW-only; UVM CQ/CC still primary) |
| C | EP BME MemWr on RQ | PASS (wire accept) |
| D | EP BME MemRd + RP CplD (DATA_STORE) | PASS when host preload matches |
| E | EP MemWr+MemRd app score vs RP DATA_STORE | PASS |

Lane matrix (`-Lanes 1|2|4`): both the PG213 RP shell and the EP PG239 PHY stay ×4.
`LINK_WIDTH` is how many serial pairs are cross-connected. Pairs above that are
driven idle on both RX sides so Detect narrows. Packet bytes are striped across
the enabled lanes only. After L0 the board checks `negotiated_width` and cfg
Link Status **NLW**. It also checks the speed (`CLS`).

`-Reverse` swaps the live pairs (×4: 0↔3 and 1↔2; ×2: 0↔1). The board requires `lane_reversed` before Cfg.

| Run (Class A+B+C+E) | Gen2 | Gen1 |
|---|---|---|
| ×4 | PASS | PASS |
| ×4 reversed | not run | PASS |
| ×2 | not run | PASS |
| ×2 reversed | PASS | PASS |
| ×1 | PASS | PASS |

EP dual-role app: `rtl/rivet_ep_dual_app.sv` (CQ/CC completer + RQ/RC bus-master).

## Observed bring-up (Rivet DUT)

The link trains at 2.5 GT/s and Recovery.Speed takes it to 5.0 GT/s, the highest speed of the EP. The RP can always do 8.0 GT/s: the example's wrapper has a `PL_LINK_CAP_MAX_LINK_SPEED` parameter but does not pass it on to the core, and with a cap set on the core itself the link never left Detect and Polling. The board starts the tests once both ends are in L0 at 5.0 GT/s and checks that the link then stays in L0. With `-Gen 1` the EP has `SPEED_CHANGE_EN=0`; the board then forces RP `cfg_ltssm_state` **0x0B → 0x10** once, because the test program waits for a Recovery that a Gen1 link does not have. Type 0 Cfg and BAR scan close. The Root Port runs `rivet_pio_classes_test0` (`rtl/tests.vh`): BAR0 writes of 1, 2 and 8 DW, every DW read back, and one 8-DW read. Class A passes on its first PIO Completion. Classes B to E (multi-DW CQ inject, EP RQ MemWr, EP MemRd) share the Root Port's `DATA_STORE` and read-data register, so the board starts them only after the test program's checks, and the program reports its verdict after them.

### `-Gen 3`

The EP is built with `GEN=3`, a 32-bit PIPE and a 128-bit user port; the test app stays 64 bits wide behind width adapters. The run makes the same checks as at Gen2, with both ends in L0 at 8.0 GT/s. **It fails today, and is expected to:** both ends change to 8.0 GT/s, and Rivet locks on the 128b/130b blocks and accepts every TS1 the RP sends. The equalization fields are not standard yet, so Rivet stays in Recovery.Equalization, and the RP falls back and returns to Detect:

```text
BLOCK LOCK - eight TS1s in a row from the RP on every lane at Gen3, lane numbers 03020100
TIMEOUT - RP back to Detect (EP Recovery.Equalization.1 at rate 3, target Gen3)
TS1s at a block rate, accepted/begun per lane: 3350/3350 3350/3350 3350/3350 3350/3350
```

The fixes are planned in [docs/design/2026-12-23-gen3-link-plan.md](../../../docs/design/2026-12-23-gen3-link-plan.md). The traffic part has not run at Gen3 yet.

## Known gaps

| Gap | Notes |
|-----|--------|
| Multi-DW write data | The RP model sends `DATA_STORE[3:0]` in every DW of a multi-DW write. The test checks burst length (the DW after each burst stays 0); distinct data per DW comes from the Class B CQ inject |
| AXI width | RP usrapp expects wide AXI-ST; do not force 64-bit on RP |
| ×1 lane reverse | N/A (single pair). |

## Layout

```text
tb/bfm/pg213_ep/
  README.md
  rtl/
    rivet_pg213_board.sv      # module board: RP BFM + Rivet EP (Class A to E)
    rivet_pg213_ep_swap.sv    # EP pin shell → Rivet+PG239
    rivet_ep_dual_app.sv      # CQ/CC completer + RQ/RC bus-master
    board_common_inc.v        # prelude for -mfcu usrapp macros
  questa/
    elaborate_rivet.do
    simulate_rivet.do
    simulate.do               # stock
  work/                       # gitignored

scripts/sim_bfm_pg213.ps1
```

UVM + Verilator remain primary gates; this BFM track is complementary.

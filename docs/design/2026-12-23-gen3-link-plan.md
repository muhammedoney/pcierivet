# Gen3 link: implementation plan

**Goal:** Rivet as a Gen3 Endpoint links up at 8.0 GT/s with AMD's PG213 Gen3 Root Port model and passes the same traffic test that it passes at Gen2, at x4, x2 and x1.

**Why:** before this plan, Rivet's Gen3 tests passed only against the project's own UVM partner, which had the same mistakes. The gaps were taken from a recording of AMD's model.

**Approach:** put the AMD bench in the repository first, so that an independent partner judges every step. Then fix the gaps in the order in which the link meets them. Each task changes the RTL and the UVM partner together.

## Global constraints

- Gen1 and Gen2 behavior does not change. The Gen2 tests and the AMD Gen2 run pass after every task.
- Every fix starts with a test that fails.
- AMD's models and recordings stay outside the repository.
- Rules come from PCIe Base 4.0, section 4.2. AMD's model shows whether they were read correctly.
- Gen4 uses the same block layer, so its UVM tests must keep passing. A Gen4 link with AMD's model is not part of this plan.

## Tasks

### Task 1: AMD Gen3 bench (done)

- `scripts\sim_bfm_pg213.ps1 -Gen 3`, using the projects that `scripts/gen_pg213_speed.tcl` makes, a 32-bit PIPE and a 128-bit user port.
- It checks L0 at 8.0 GT/s on both ends, that the link stays there, and then traffic.
- **Done when** it runs and fails for the known reason: Rivet stays in Recovery.RcvrCfg.

### Task 2: speed change from 2.5 GT/s (done)

- Cause: a Root Port that wants 8.0 GT/s sends EQ TS2s, with a preset in symbol 6 (AMD sends `A0`). `rivet_mac_os_rx` accepts a TS only if symbols 6 to 15 all hold the identifier, so it drops them.
- Accept EQ TS1 and EQ TS2 at 2.5 and 5.0 GT/s and keep the preset.
- Go straight to the highest rate that both ends advertise, up to 8.0 GT/s, not one step at a time. 16.0 GT/s is still reached from 8.0 GT/s.
- UVM: the partner sends EQ TS2s.
- **Done when** both ends change to 8.0 GT/s in the AMD bench.

### Task 3: ordered sets and scrambling (done)

- Sync header `01` for ordered sets, `10` for data.
- EIEOS after a speed change and at its regular interval. It restarts the scramblers.
- One scrambler seed per lane.
- TS symbols 10 to 15, with DC balance in symbols 14 and 15.
- SDS before the data stream.
- SKP with its end symbol and three LFSR bytes, at the standard interval. The receiver accepts the lengths that a PHY can produce.
- Also found on the way:
  - The scrambler polynomial had its taps mirrored.
  - Electrical Idle ended one cycle after the first word of data, which cut off the start of the EIEOS.
  - In the AMD benches Questa kept the default value of a connected input port as a second driver (`vopt +acc=npr`), so parts of the MAC did not see the rate. The benches now compile with `-svinputport=var`.
- Left out: the Control SKP set of 16.0 GT/s.
- **Done when** a unit test matches the ordered sets of the standard, and Rivet reports block lock and TS1s from AMD's model.

### Task 4: `TxDataValid` pacing (done)

- 128 bits of each block fit the PIPE, the two header bits do not. The transmitter must pause at the interval the PHY expects.
- AMD's Root Port pauses for one cycle after every 64 words, counted from the first word after Electrical Idle. Rivet does the same.
- **Done when** the PHY model passes a long data stream without a lost or repeated block.

### Task 5: equalization (done)

- Standard fields in TS1 symbols 6 to 9: phase, preset, FS and LF or coefficients, parity. The present format is not the standard one.
- Endpoint side of phases 0 to 3. Phase 2 asks for no change, phase 3 applies what the Root Port asks for through the PHY's equalization ports.
- Start from the presets of the EQ TS2s (`rx_eq_preset` of `rivet_mac_os_rx`).
- If equalization or Recovery.RcvrLock at 8.0 GT/s times out, go back to 2.5 GT/s through Recovery.Speed, not to Detect. The equalization timeouts are 24 ms for every phase and are not scaled in simulation today.
- **Done when** AMD's model goes through equalization to L0 at 8.0 GT/s.
- Found on the way: completions, config completions and MSIs left the transaction layer in 8-byte beats, which the 16 and 32 byte link layers sent with gaps. `rivet_tl_tx_pack` fills the beats.

### Task 6: data stream at x1 and x2 (done)

- A token must start on a DW boundary of the PIPE word.
- **Done when** the token unit test covers x1, x2 and x4.
- Result: the transmitter and the receiver already did this, so the RTL did not change. The new tests cover it, and AMD's Root Port passes the traffic test at x1 and x2. Only the UVM partner was wrong: on a link narrower than the port it read none of Rivet's packets at 8.0 GT/s.

### Task 7: full check (done)

- AMD Gen3 bench with traffic at x4, x2 and x1, and reversed lanes, each also with all equalization phases (`-FullEq`).
- AMD Gen2 and Gen1 runs, openPCIE_BFM, the full UVM regression on RTL and on netlists, lint, and the throughput tests.
- Timing of the Gen3 controller out of context at 250 MHz.
- Update the documents and the result tables.
- Result: all checks pass, see [verification.md](../verification.md). The controller had missed 250 MHz by 0.353 ns after Task 5. Four paths were shortened without changing behavior on the link, and it now meets it.

## Not part of this plan

- A Gen3 bitstream for the VCU118. It follows once Gen2 works on the board.
- Gen4 against AMD's model.
- Equalization quality on a real channel. Simulation has no analog channel.

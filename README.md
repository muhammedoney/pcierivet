# Rivet

Rivet is an open-source PCI Express controller written in SystemVerilog for FPGAs. It implements the transaction, data link, and physical (MAC/LTSSM) layers in soft logic and ends at a standard PIPE interface, so it can sit on top of a vendor transceiver PHY instead of the vendor's hard PCIe block.

Licensed under Apache-2.0.

## Status

Rivet is pre-silicon: everything below is verified in simulation. It has not yet been brought up on a board.

| | |
|---|---|
| Port roles | Endpoint, Root Port, switch Upstream Port, switch Downstream Port |
| Link speeds | Gen2 (5 GT/s), Gen3 (8 GT/s), Gen4 (16 GT/s) |
| Link widths | x1, x2, x4 |
| FPGA builds | Timing-clean bitstreams for AMD VCU118 (Gen2 and Gen4 x4 Endpoint) and VMK180 (Gen2 x4 Endpoint). Intel Stratix 10 GX project in progress |
| Not started | Gen5, x8/x16, DMA engine, SR-IOV |

## Features

- **Link layer:** full LTSSM including Recovery, speed change, Gen3/Gen4 equalization, lane reversal, link-width negotiation, Hot Reset, Disabled, and ASPM L0s/L1.
- **Data link layer:** ACK/NAK with replay buffer, LCRC-32, DLLP CRC-16, flow-control initialization and updates.
- **Transaction layer:** Type 0 and Type 1 configuration space, Mem32/Mem64, IO, Messages, completions, MSI and MSI-X, basic AER.
- **User interface:** AXI4-Stream CQ/CC/RQ/RC channels and a `cfg_mgmt` port that follow the naming and semantics of the AMD PCIe hard block (PG213), so designs written against that block port over with little change. The datapath is 64, 128, or 256 bits for Gen2, Gen3, and Gen4.
- **Vendor-neutral core:** no FPGA primitives inside the controller. Vendor transceivers live in separate PHY wrappers.

## Architecture

<p align="center">
  <img src="docs/rivet-architecture.svg" alt="Layered architecture of the Rivet PCIe controller: user logic, clock-domain crossing, transaction layer, data link layer, physical layer (MAC), PIPE, vendor PHY, and serial lanes" width="860">
</p>

More detail: [docs/architecture.md](docs/architecture.md).

## Getting started

To set up the full verification environment (lint, unit benches, UVM regression and the openPCIE_BFM cross-check), follow [docs/verification-setup.md](docs/verification-setup.md).

### Requirements

| Task | Tool |
|------|------|
| Lint | [Verilator](https://verilator.org) |
| Simulation | Siemens Questa with UVM (the testbench uses UVM; open-source simulators are not supported yet) |
| AMD builds | Vivado 2024.2, with a license for the target device |
| Intel builds | Quartus Prime Pro 25.3 |

Clone with submodules (the CDC FIFOs come from them):

```sh
git clone --recursive https://github.com/muhammedoney/rivet.git
```

### Lint

```sh
scripts/lint.sh          # Linux / macOS
scripts\lint.ps1         # Windows
```

### Run a simulation

The arguments are test name, lane count, and optionally `MODE` (0 = EP, 1 = RC, 2 = USP, 3 = DSP):

```sh
scripts/sim_questa.sh ltssm_l0_gen2_x4 4                 # Gen2 x4 Endpoint reaches L0
scripts/sim_questa.sh smoke_tlp_rq_memwr_gen2_x4 4       # posted write from the user port
```

The full test list and what each test checks are in [docs/verification.md](docs/verification.md).

### Use it in a design

The FPGA projects under [fpga/](fpga) are the reference integrations: each one instantiates `rivet_pcie_ctrl`, the vendor PHY, and a small BAR0 memory responder. Start from the shell for your board. The parameters and ports are described in [docs/architecture.md](docs/architecture.md) and [docs/pg213-interface.md](docs/pg213-interface.md).

## Hardware targets

| Board | FPGA | Project | State |
|-------|------|---------|-------|
| AMD Virtex UltraScale+ VCU118 | XCVU9P | [fpga/vcu118](fpga/vcu118) | Gen2 and Gen4 x4 Endpoint bitstreams. First bring-up target |
| AMD Versal Prime VMK180 | XCVM1802 | [fpga/vmk180](fpga/vmk180) | Gen2 x4 Endpoint bitstream; Gen4 project scripted |
| Intel Stratix 10 GX dev kit | 1SG280HU2F50E2VG | [fpga/s10gx](fpga/s10gx) | Gen2 x4 Endpoint project (H-tile PHY), compile in progress |
| Intel Agilex 7 I-Series dev kit | AGIB027R29A1E1VB | [fpga/agi027](fpga/agi027) | Controller compile check only (no PHY) |

## Performance

Simulated throughput of the Endpoint at x4, eight back-to-back TLPs per payload size:

![Rivet x4 throughput versus payload size for Gen2, Gen3, and Gen4](docs/perf-rq-sweep.svg)

At 1024-byte payloads, the largest the Endpoint advertises, posted writes reach about 1950 MB/s (Gen2), 3880 MB/s (Gen3), and 7850 MB/s (Gen4), and reads about 1630, 3080, and 5920 MB/s. Last measured on 23 December 2026. These numbers are measured at the user AXI4-Stream port, not on the wire; see [docs/performance.md](docs/performance.md) for the method and the full tables.

## Documentation

| Document | Contents |
|----------|----------|
| [architecture.md](docs/architecture.md) | Blocks, parameters, modes |
| [mac.md](docs/mac.md), [dll.md](docs/dll.md), [pipe-notes.md](docs/pipe-notes.md) | Physical and data link layer design |
| [pg213-interface.md](docs/pg213-interface.md) | User interface compared with the AMD PG213 hard block |
| [gen-evolution.md](docs/gen-evolution.md) | What changes from Gen2 to Gen3 to Gen4 |
| [verification-setup.md](docs/verification-setup.md) | Setting up the verification environment on your machine |
| [verification.md](docs/verification.md) | Test plan and how to run each test |
| [performance.md](docs/performance.md) | Throughput measurements |
| [bring-up.md](docs/bring-up.md) | First power-on in a host PC: steps, expected results, and fault finding |
| [hardware.md](docs/hardware.md), [boards.md](docs/boards.md) | Target boards and PHY choices |
| [roadmap.md](docs/roadmap.md) | Completed milestones and what is next |
| [rtl-style.md](docs/rtl-style.md) | Coding style |
| [design/](docs/design) | Design notes from past milestones |

PCIe, PIPE, and AMD PG213/PG239/PG345 specifications are not included; obtain them from PCI-SIG, Intel, and AMD.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Bug reports and review of the protocol implementation are welcome through GitHub issues.

## Hardware support

Board bring-up is blocked on hardware. If you can lend or donate a **VCU118** (EK-U1-VCU118-G, Rev 2.0 or later) or a **VMK180** (EK-VMK180-G), or help with simulator licensing, please open an issue.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

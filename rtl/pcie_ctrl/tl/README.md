# Transaction layer (`rtl/pcie_ctrl/tl`)

Configuration space, TLP routing, and the user AXI4-Stream channels. The channel names and descriptor formats follow AMD PG213; see [docs/pg213-interface.md](../../../docs/pg213-interface.md) for the field-by-field comparison.

## Configuration and routing

| Module | Role |
|--------|------|
| `rivet_tl_cfg_space` | One physical function, 4 KiB configuration space. Type 0 header for EP/USP, Type 1 bridge header for RC/DSP, plus PM, MSI, MSI-X, and PCIe capabilities. Shared by link config requests and the `cfg_mgmt` port |
| `rivet_tl_cfg` | Completes incoming CfgRd/CfgWr; returns UR for a bus that is not this port's |
| `rivet_tl_rx_route` | Sorts received TLPs into config, memory/IO/message requests, and completions |
| `rivet_tl_tx_mux` | Arbitrates config completions and user completions toward the DLL |
| `rivet_tl_credit` | Classifies TLPs into credit types for consume (TX) and release (RX) |
| `rivet_tl_fc_stub` | Finite receive buffer accounting and UpdateFC credit release |
| `rivet_tl_msi` | Turns MSI / MSI-X requests into posted MemWr TLPs |
| `rivet_tl_aer` | Basic error reporting: `cfg_err_*` inputs to status outputs and Device Status |

## User channels

Each channel has a 64-bit (Gen2), 128-bit (Gen3), and 256-bit (Gen4) implementation. The top level picks one by `AXI_DATA_WIDTH`, which follows `GEN`.

| Channel | Direction | 64-bit | 128-bit | 256-bit |
|---------|-----------|--------|---------|---------|
| CQ, completer request | link to user | `rivet_tl_cq` | `rivet_tl_cq` | `rivet_tl_cq256` |
| CC, completer completion | user to link | `rivet_tl_cc` | `rivet_tl_cc` | `rivet_tl_cc256` |
| RQ, requester request | user to link | `rivet_tl_rq` | `rivet_tl_rq_wide` | `rivet_tl_rq_g4` |
| RC, requester completion | link to user | `rivet_tl_rc` | `rivet_tl_rc_wide` | `rivet_tl_rc_wide` |

`rivet_tl_pio_app` is a small BAR0 memory that answers CQ requests on CC. The FPGA reference designs and several tests use it as the user application.

Descriptor and `tuser` helpers live in `rivet_pkg`.

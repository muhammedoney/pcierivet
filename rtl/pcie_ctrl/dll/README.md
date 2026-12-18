# DLL (`rtl/pcie_ctrl/dll`)

Data link layer on `pclk`: sequence numbers, LCRC, ACK/NAK and replay, DLLPs, and flow control. Design notes: [docs/dll.md](../../../docs/dll.md).

## Block diagram

```mermaid
flowchart TB
  subgraph north["TL / FC"]
    TL["tl_tx / tl_rx stream<br/>+ FC sideband"]
  end

  subgraph dll["rivet_dll"]
    SM["rivet_dll_sm"]
    FC["rivet_dll_fc"]
    PACK["rivet_dll_tl_pack"]
    UNPACK["rivet_dll_tl_unpack"]
    TLP_TX["rivet_dll_tlp_tx"]
    TLP_RX["rivet_dll_tlp_rx"]
    REPLAY["rivet_dll_replay"]
    DLLP_TX["rivet_dllp_tx"]
    DLLP_RX["rivet_dllp_rx"]
  end

  subgraph south["MAC"]
    MAC["dll_tx / dll_rx beats<br/>+ sideband"]
  end

  TL --> PACK --> TLP_TX
  TLP_RX --> UNPACK --> TL
  FC <--> TL
  SM --> FC
  SM -->|tlp_tx_en / replay_en| TLP_TX
  TLP_TX --> REPLAY
  REPLAY --> TLP_TX
  TLP_RX -->|ACK/NAK| DLLP_TX
  FC --> DLLP_TX
  DLLP_TX --> MAC
  TLP_TX --> MAC
  MAC --> DLLP_RX
  MAC --> TLP_RX
  DLLP_RX --> FC
  DLLP_RX --> TLP_RX
  SM -->|dl_up| MAC
```

## Hierarchy

```text
rivet_dll
├── rivet_dll_sm
├── rivet_dll_fc
├── rivet_dll_tl_pack
├── rivet_dll_tl_unpack
├── rivet_dll_replay
├── rivet_dllp_tx          # uses rivet_dll_crc16
├── rivet_dllp_rx          # uses rivet_dll_crc16
├── rivet_dll_tlp_tx       # Gen2, 8-byte beats
├── rivet_dll_tlp_tx16     # Gen3/Gen4, 16- or 32-byte beats
├── rivet_dll_tlp_rx       # Gen2, 8-byte beats
└── rivet_dll_tlp_rx16     # Gen3/Gen4, 16- or 32-byte beats
```

## Modules

| Module | Role |
|--------|------|
| `rivet_dll` | Top; FC + DL SM + TL stream + TLP/ACK/NAK/replay |
| `rivet_dll_sm` | DLCMSM: Inactive / Init / Active (+ replay busy); `dl_up` |
| `rivet_dll_fc` | InitFC1/2, UpdateFC, CL/CC, TX credit gate |
| `rivet_dllp_tx` | Build 6-byte wire DLLP + CRC-16 → 64-bit MAC beat |
| `rivet_dllp_rx` | Parse MAC DLLP beat; CRC check; demux |
| `rivet_dll_crc16` | DLLP 16-bit CRC |
| `rivet_dll_tl_pack` | TL AXI-ST-like → whole TLP payload |
| `rivet_dll_tl_unpack` | Whole TLP payload → TL AXI-ST-like |
| `rivet_dll_tlp_tx` | Seq# + LCRC append; replay push |
| `rivet_dll_tlp_rx` | LCRC/seq check; ACK/NAK request |
| `rivet_dll_tlp_tx16`, `rivet_dll_tlp_rx16` | Wide (Gen3/Gen4) versions of the TLP transmitter and receiver, cut-through on TX |
| `rivet_dll_lcrc32` | TLP LCRC-32 (the wide path uses the folded function in `rivet_crc_fold.svh`) |
| `rivet_dll_replay` | Retry buffer (parametric slots) |
| `rivet_dll_mac_if` | DLL↔MAC port contract (beats + sideband) |

DLL↔MAC types: [`rivet_dll_mac_if.sv`](rivet_dll_mac_if.sv) + `rivet_pkg`.  
The TL-to-DLL stream is an internal AXI-Stream-like bus whose width follows `GEN`; it is not the user CQ/CC/RQ/RC interface.

# MAC (`rtl/pcie_ctrl/mac`)

Physical layer logic on `pclk`: link training, ordered sets, scrambling, framing, and the PIPE interface. It frames K-symbols at Gen1/Gen2 (the PHY does the 8b/10b encoding) and 128b/130b blocks at Gen3/Gen4. Design notes: [docs/mac.md](../../../docs/mac.md).

## Block diagram

```mermaid
flowchart TB
  subgraph north["DLL / status"]
    DLL["dll_tx / dll_rx / sideband"]
    STAT["ltssm_state · link_up"]
  end

  subgraph mac["rivet_mac"]
    LTSSM["rivet_ltssm"]
    TIMER["rivet_mac_timer"]
    OS_TX["rivet_mac_os_tx"]
    SCR["rivet_mac_scrambler"]
    MAP["rivet_mac_lane_map"]
    DESC["rivet_mac_descrambler"]
    OS_RX["rivet_mac_os_rx"]
    ADAPT["rivet_mac_pipe_adapter"]
  end

  subgraph south["PIPE"]
    PIPE["flat PG239-aligned ports"]
  end

  DLL -.-> OS_TX
  OS_RX -.-> DLL
  LTSSM --> STAT
  LTSSM <--> TIMER
  LTSSM -->|os_req, TS fields| OS_TX
  OS_TX -->|sent_cnt| LTSSM
  OS_RX -->|TS / Idle / deskew| LTSSM
  OS_TX --> SCR --> MAP --> ADAPT --> PIPE
  PIPE --> ADAPT --> MAP --> DESC --> OS_RX
  LTSSM <-->|cmd / status| ADAPT
```

## Hierarchy

```text
rivet_mac
├── rivet_ltssm
│   └── rivet_mac_timer
├── rivet_mac_os_tx
├── rivet_mac_scrambler
├── rivet_mac_lane_map
├── rivet_mac_descrambler
├── rivet_mac_os_rx
└── rivet_mac_pipe_adapter
```

## Modules

| Module | Role |
|--------|------|
| `rivet_mac` | Top wrapper; wires the blocks below |
| `rivet_ltssm` | Link training state machine: Detect, Polling, Configuration, Recovery (speed change and equalization), L0, L0s, L1, Hot Reset, Disabled, Loopback |
| `rivet_mac_timer` | Shared LTSSM timeout counter |
| `rivet_mac_os_tx` | Ordered-set and TS encoder, SKP cadence, DLLP and TLP framing (K-symbols at Gen2, framing tokens at Gen3/Gen4) |
| `rivet_mac_os_rx` | Ordered-set, TS, and Idle detection, lane deskew, DLLP and TLP deframing toward the DLL |
| `rivet_mac_scrambler` | Per-lane TX scrambler (Gen2 LFSR-16, Gen3/Gen4 LFSR-23) |
| `rivet_mac_descrambler` | Per-lane RX descrambler |
| `rivet_mac_lane_map` | Logical-to-physical lane mapping, including lane reversal |
| `rivet_mac_pipe_adapter` | Symbols and LTSSM commands to PIPE signals (rate, power-down, TX equalization) |

DLL↔MAC types: [`../dll/rivet_dll_mac_if.sv`](../dll/rivet_dll_mac_if.sv).
DLLP CRC: [`../dll/rivet_dll_crc16.sv`](../dll/rivet_dll_crc16.sv).

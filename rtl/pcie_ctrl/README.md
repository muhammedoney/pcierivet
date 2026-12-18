# Controller RTL (`rtl/pcie_ctrl`)

`rivet_pcie_ctrl` is the soft PCIe controller. It takes the user AXI4-Stream channels on one side and drives a PIPE PHY on the other. Nothing in this tree uses vendor primitives.

```text
rtl/pcie_ctrl/
  rivet_pkg.sv          Shared types, parameters, and encodings
  rivet_pcie_ctrl.sv    Top level: wires TL, DLL, MAC, and the clock crossing
  rivet_crc_fold.svh    Generated LCRC-32 folding function (scripts/gen_crc_fold.py)
  tl/                   Transaction layer and configuration space
  dll/                  Data link layer
  mac/                  Physical layer logic: LTSSM, ordered sets, framing, PIPE adapter
  cdc/                  user_clk <-> pclk crossing
```

The datapath width follows `GEN`: 8 bytes per cycle at Gen2, 16 at Gen3, and 32 at Gen4. Each layer has a 64-bit implementation and wide variants that the top level selects by generation.

The posted-write forwarder between a switch upstream and downstream port is outside the controller, in [`rtl/switch/`](../switch).

Design notes: [architecture](../../docs/architecture.md), [MAC](../../docs/mac.md), [DLL](../../docs/dll.md), [PIPE](../../docs/pipe-notes.md).

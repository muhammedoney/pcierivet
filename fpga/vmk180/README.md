# VMK180 Endpoint

Reference design for the AMD Versal Prime VMK180 kit (EK-VMK180-G, XCVM1802). It builds Rivet as an x4 Endpoint on the PCIe edge connector with a small BAR0 memory, so a host can enumerate the card and read and write BAR0.

| Image | Command argument | Output folder |
|-------|------------------|---------------|
| Gen2 x4 Endpoint | none | `fpga/vmk180/build/` |
| Gen4 x4 Endpoint | `4 ep` | `fpga/vmk180/build/gen4_ep/` |

## Build

Requires Vivado 2024.2 with XCVM1802 device support. From the repository root in `cmd.exe`:

```text
fpga\vmk180\create_project.cmd          :: create the project and generate the PHY IP
fpga\vmk180\impl.cmd                    :: synthesis, implementation, and programming image
```

Add `4 ep` to both commands for the Gen4 image. `synth.cmd` runs synthesis only. The scripts find Vivado through `%VIVADO_PATH%`, `%XILINX_VIVADO%`, `PATH`, or the default install folders. They can also be run directly with `vivado -mode batch -source fpga/vmk180/<script>.tcl`.

Generated IP and the Vivado project stay in `build/` and are not committed. If the IP generator rejects a setting or a port width, the script prints the legal values and stops.

To build on another machine without cloning, `pack_transfer.cmd` (or `pack_transfer.sh`) zips the sources needed for this project.

## What is in the image

| Block | Configuration |
|-------|---------------|
| PHY | PG345 (`pcie_phy_versal`), x4, GT quad 103 (`GTY_QUAD_X0Y3`), 100 MHz reference clock on `GTY_REFCLK_X0Y6` (W39/W40) |
| `rivet_pcie_phy_wrap` | Adapts the controller's PIPE signals to PG345, which uses per-lane control pins |
| `rivet_pcie_ctrl` | `MODE=EP`, `LANES=4`, `GEN=2` or `4`, speed change enabled |
| `rivet_tl_pio_app` | BAR0 Mem32 memory; configuration requests are answered inside the controller |
| RQ / RC | Tied idle (the design does not start its own requests) |

## LEDs and reset

| LED | Ref | Meaning |
|-----|-----|---------|
| 0 | DS6 | Link up |
| 1 | DS5 | PHY ready |
| 2 | DS4 | Heartbeat from the PIPE clock |
| 3 | DS3 | LTSSM in L0 |

Push button SW4 (G37) holds the PHY and controller in reset. The slot's PERST# signal reaches the Versal processing system on MIO38 but is not routed to the programmable logic in this design, so release SW4 after the host has powered the slot.

## Bring-up

1. Program the VMK180 while it is in a host PCIe slot, then release SW4.
2. LED 1 lights when the PHY is ready. LEDs 0 and 3 together mean the link reached L0.
3. On the host, the card should appear in `lspci`. Reading and writing BAR0 checks the data path.
4. If L0 is never reached, add an ILA on `link_up` and `cfg_ltssm_state` in `rivet_vmk180_ep`.

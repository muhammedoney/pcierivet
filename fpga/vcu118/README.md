# VCU118 Endpoint

Reference design for the AMD Virtex UltraScale+ VCU118 kit (EK-U1-VCU118-G, XCVU9P). It builds Rivet as an x4 Endpoint on the PCIe edge connector with a small BAR0 memory, so a host can enumerate the card and read and write BAR0.

| Image | Command argument | Output |
|-------|------------------|--------|
| Gen2 x4 Endpoint | none | `fpga/vcu118/build/` |
| Gen4 x4 Endpoint | `4 ep` | `fpga/vcu118/build/gen4_ep/rivet_vcu118_gen4_ep.bit` |

## Build

Requires Vivado 2024.2 with XCVU9P device support. From the repository root in `cmd.exe`:

```text
fpga\vcu118\create_project.cmd          :: create the project and generate the PHY IP
fpga\vcu118\impl.cmd                    :: synthesis, implementation, and bitstream
```

Add `4 ep` to both commands for the Gen4 image. `synth.cmd` runs synthesis only. The scripts find Vivado through `%VIVADO_PATH%`, `%XILINX_VIVADO%`, `PATH`, or the default install folders. They can also be run directly with `vivado -mode batch -source fpga/vcu118/<script>.tcl`.

The part is `xcvu9p-flga2104-2L-e`. If the installed VCU118 board files are not version 2.4, the script keeps the part and prints a warning. Generated IP and the Vivado project stay in `build/` and are not committed. If the IP generator rejects a setting, the script prints the legal values and stops.

To build on another machine without cloning, `pack_transfer.cmd` (or `pack_transfer.sh`) zips the sources needed for this project.

## What is in the image

| Block | Configuration |
|-------|---------------|
| PHY | PG239 (`pcie_phy_0`), x4, 5.0 GT/s (Gen2) or 16.0 GT/s (Gen4), 100 MHz reference clock, lane 0 at `GTYE4_CHANNEL_X1Y35` (quad 227) |
| `rivet_pcie_ctrl` | `MODE=EP`, `LANES=4`, `GEN=2` or `4`, speed change enabled |
| `rivet_tl_pio_app` | BAR0 Mem32 memory; configuration requests are answered inside the controller |
| `rivet_dbg_regs` | Gen2 only: debug page at BAR0 `0x8000`–`0x80FF` (below) |
| RQ / RC | Tied idle (the design does not start its own requests) |

## LEDs and reset

| LED | Ref | Meaning |
|-----|-----|---------|
| 0 | DS37 | Link up |
| 1 | DS36 | PHY out of reset |
| 2 | DS35 | Heartbeat from the PIPE clock |
| 7:3 | DS34–DS30 | LTSSM state, bits 4:0. L0 is `0x10`, so LED 7 alone means L0 |

The design is held in reset while slot PERST# (AM17) is low or CPU_RESET (SW9) is pressed.
The debug page is reset only by CPU_RESET, so its counters survive PERST# and host reboots.

## Debug page

In the Gen2 image, BAR0 byte offsets `0x8000`–`0x80FF` read link status and error counters instead of the memory. All registers are 32-bit and read-only, except CLEAR. Counters saturate at `0xFFFF_FFFF`. Use 32-bit reads: a longer read returns the first register followed by zeros.

| Offset | Name | Contents |
|---|---|---|
| `0x8000` | ID | `0x5249_5654` ("RIVT") |
| `0x8004` | BUILD_ID | First 8 hex digits of the commit the image was built from |
| `0x8008` | BUILD_DATE | Build date, BCD `YYYYMMDD` |
| `0x800C` | LINK | `[5:0]` LTSSM state, `[8]` link up, `[11:9]` PIPE rate |
| `0x8010` | LTSSM_HIST0 | Last four distinct LTSSM states, newest in `[7:0]` |
| `0x8014` | LTSSM_HIST1 | The four before those |
| `0x8018` | CNT_RECOVERY | Entries into Recovery.RcvrLock |
| `0x801C` | CNT_RXERR | PIPE cycles with RxStatus `100`–`111` on any lane |
| `0x8020` | CNT_LCRC_ERR | Received TLPs that failed LCRC |
| `0x8024` | CNT_NAK_TX | NAKs sent |
| `0x8028` | CNT_NAK_RX | NAKs received |
| `0x802C` | CNT_REPLAY | Replays started |
| `0x8030` | CNT_REPLAY_ROLL | REPLAY_NUM rollovers (each one retrains the link) |
| `0x8034` | CNT_LINK_DOWN | Times link up fell |
| `0x803C` | CLEAR | Write any value: clear the counters and history |

## Bring-up

1. Program the VCU118 while it is in a host PCIe slot.
2. LED 1 lights when the PHY is out of reset. LED 0 on with LEDs 7:3 showing `10000` means the link reached L0.
3. On the host, the card should appear in `lspci`. Reading and writing BAR0 checks the data path.
4. If L0 is never reached, add an ILA on `link_up` and `cfg_ltssm_state` in `rivet_vcu118_ep`.

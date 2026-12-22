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

### Timing margin and CDC review

`vivado -mode batch -source fpga/vcu118/sweep_impl.tcl` implements the Gen2 project with five strategies from one synthesis and writes `build/impl_sweep.csv`. It passes only if every strategy reaches WNS of at least +0.100 ns and WHS of at least 0. Add `-tclargs -reroute` to keep the finished placements and repeat only the routing. It also runs `report_cdc` and `report_methodology` on the first routed run and fails on any unwaived critical item. Waived items and their reasons are in `constraints/vcu118_waivers.xdc`. All of them come from the constraints of the AMD PHY IP. Results are in [docs/verification.md](../../docs/verification.md#implementation-strategy-sweep).

The Gen2 builds (`impl.tcl`, `sweep_impl.tcl`, and `export_funcsim.tcl`) route with 0.150 ns of extra setup uncertainty and remove it before timing is reported (`route_margin.tcl`). Without it, the router can use up setup slack on short paths while it fixes hold.

## What is in the image

| Block | Configuration |
|-------|---------------|
| PHY | PG239 (`pcie_phy_0`), x4, 5.0 GT/s (Gen2) or 16.0 GT/s (Gen4), 100 MHz reference clock, lane 0 at `GTYE4_CHANNEL_X1Y35` (quad 227) |
| `rivet_pcie_ctrl` | `MODE=EP`, `LANES=4`, `GEN=2` or `4`, speed change enabled |
| `rivet_tl_pio_app` | BAR0 Mem32 memory; configuration requests are answered inside the controller |
| `rivet_dbg_regs` | Gen2 only: debug page at BAR0 `0x8000`–`0x80FF` (below) |
| `ila_link` | Link ILA on the PIPE clock, 8192 samples (below) |
| RQ / RC | Tied idle (the design does not start its own requests) |

## LEDs and reset

| GPIO_LED | Ref | Meaning |
|-----|-----|---------|
| 0 | DS7 | Link up |
| 1 | DS6 | PHY out of reset |
| 2 | DS8 | Heartbeat from the PIPE clock |
| 7:3 | DS18, DS13, DS12, DS10, DS9 | LTSSM state, bits 4:0. L0 is `0x10`, so LED 7 alone means L0 |

References are from UG1224 v1.5, Table 3-29. DS34 is the board's own "FPGA done" LED.

The design is held in reset while slot PERST# (AM17) is low or CPU_RESET (SW5) is pressed.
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

## Link ILA

The image carries one ILA, `ila_link`, clocked by the PIPE clock. The hardware manager reads it over JTAG together with the `.ltx` probes file that implementation writes next to the bitstream (`build/rivet_vcu118.runs/impl_1/rivet_vcu118_ep.ltx`). The PIPE clock comes from the GT, so the ILA answers only while the slot supplies its 100 MHz reference clock, that is, while the host is powered. The debug hub runs on the same clock, so the hardware manager loses the core while the PHY is in reset (PERST# low, for example during a host reboot): run `refresh_hw_device` and re-arm the trigger after the reset. The PIPE clock is 125 MHz at Gen1 and 250 MHz at Gen2.

| Probe | Width | Signal |
|---|---|---|
| `ila_ltssm` | 6 | LTSSM state (L0 is `0x10`) |
| `ila_link_up` | 1 | Link up |
| `ila_rate` | 3 | PIPE rate (0 Gen1, 1 Gen2) |
| `ila_rxstatus` | 12 | RxStatus, 3 bits per lane |
| `ila_rxvalid` | 4 | RxValid per lane |
| `ila_rxelecidle` | 4 | RxElecIdle per lane |
| `ila_phystatus` | 4 | PhyStatus per lane |
| `ila_dl_event` | 5 | LCRC error, NAK sent, NAK received, replay, REPLAY_NUM rollover |
| `ila_poll_dwell` | 24 | Cycles spent in Polling without a break, saturating |
| `ila_cfg_dwell` | 24 | Cycles spent in Configuration without a break, saturating |
| `ila_recov_cnt4` | 1 | Bit 4 of CNT_RECOVERY |

Saved triggers, sourced in the hardware manager after programming (each first checks that its probes are in the loaded `.ltx`):

| Script | Triggers on |
|---|---|
| `debug/trig_stuck_polling.tcl` | 2^24 PIPE cycles in Polling (134 ms: training runs at Gen1, 125 MHz) |
| `debug/trig_stuck_config.tcl` | 2^24 PIPE cycles in Configuration |
| `debug/trig_recovery_loop.tcl` | The 16th entry into Recovery |
| `debug/trig_link_drop.tcl` | Link up falling |

`vivado -mode batch -source fpga/vcu118/debug/check_ltx.tcl` checks the trigger probes against the built `.ltx` without hardware.

## Bring-up

1. Program the VCU118 while it is in a host PCIe slot.
2. LED 1 lights when the PHY is out of reset. LED 0 on with LEDs 7:3 showing `10000` means the link reached L0.
3. On the host, the card should appear in `lspci -d 10ee:a5e0`. If the FPGA was programmed after the host booted, rescan first: `echo 1 | sudo tee /sys/bus/pci/rescan`.
4. `sudo python3 tools/rivet_host.py info` prints the debug page, and `memtest` writes and reads back the 1 KiB BAR0 memory (see below).
5. If L0 is never reached, arm `trig_stuck_polling.tcl` or `trig_stuck_config.tcl` (whichever range the LEDs show) and read the debug page.

### Host script

`tools/rivet_host.py` needs Linux, root, and Python 3.8 or newer, and no driver.

| Command | What it does |
|---|---|
| `info` | Prints the build, link state, LTSSM history, and error counters |
| `memtest` | Writes all zeros, all ones, walking ones, and address-as-data to the 1 KiB memory and reads each back. Overwrites the memory |
| `clear` | Clears the counters and history |

It finds the card by vendor and device ID (`10ee:a5e0`) and refuses any other device. With two cards, pass `--bdf`. The exit status is 0 for good, 1 for a failed memory test, and 2 if the card cannot be used. `info` and `clear` need the debug page, which only the Gen2 image has.

Its tests run without hardware: `python3 -m unittest tools/test_rivet_host.py`.

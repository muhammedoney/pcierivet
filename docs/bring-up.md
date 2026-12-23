# Bring-up runbook: VCU118 Gen2 x4 Endpoint

This is the procedure for the first power-on of Rivet in a host PC, and what to do when a step does not go as expected. The image is the Gen2 x4 Endpoint in [fpga/vcu118](../fpga/vcu118/README.md): 64 KiB BAR0 with a 1 KiB memory and a debug page, and a link ILA.

**Status:** everything here that can run without a board has been run ([verification.md](verification.md)). No step has been tried on hardware yet. Values marked *expected* come from simulation, Vivado reports, or the design itself.

Board facts are from the VCU118 user guide, UG1224 v1.5.

## Order of work

Take the stages in this order. Go on only when the check passes; otherwise go to the section in the last column.

| Stage | Do | Go on when | If not |
|---|---|---|---|
| 1 | Build the image, note its BUILD_ID ([2](#2-build-the-image)) | `PASS: bitstream timing closed`, and `check_ltx.tcl` passes | Do not use the image |
| 2 | Install the board, boot the host, program over JTAG ([3](#3-install-the-board), [4.1](#41-boot-the-host), [4.2](#42-program-the-fpga)) | DS34 is on and LED 2 flashes | [7.1](#71-no-leds-or-the-phy-never-leaves-reset) |
| 3 | Read the LEDs ([4.3](#43-read-the-leds)) | L0: LED 0 on, only DS18 lit of the state LEDs | [7.2](#72-link-does-not-come-up) |
| 4 | Rescan and read `lspci` ([4.4](#44-find-the-card-from-the-host)) | `LnkSta: Speed 5GT/s, Width x4`, and Region 0 has an address | [7.3](#73-link-up-but-the-card-is-not-in-lspci), [7.4](#74-the-link-is-slower-or-narrower-than-gen2-x4) |
| 5 | `rivet_host.py` `info`, `memtest`, `info` ([4.5](#45-test-bar0)) | BUILD_ID matches, `memtest` passes, error counters stay the same | [7.5](#75-bar0-errors), [7.6](#76-counters-grow) |
| 6 | One hour of link up, then a warm reboot ([4.5](#45-test-bar0)) | No error counter grows, and the card is found again | [7.6](#76-counters-grow) |
| 7 | Load from flash ([5](#5-loading-from-flash)) | The card is there after a cold start | Keep using JTAG |

## 1. What you need

| Item | Notes |
|---|---|
| VCU118, Rev 2.0 or later | Earlier boards have a different FPGA core voltage and a BPI flash, and this image is not built for them |
| Linux PC (the *host*) | A free x16-size (or open-ended) slot, because the card has an x16 edge connector. The slot needs at least 4 working lanes. The card's fan and rear screws need the slots on both sides free as well |
| ATX adapter cable for J15 | AMD part 2600304, a 4-pin peripheral plug to the board's 6-pin J15 |
| Micro-USB cable | To J106, the on-board USB JTAG |
| Second computer (the *lab PC*) | Runs the Vivado 2024.2 hardware manager. It can be the host itself, but then you lose the ILA every time the host reboots |
| On the host | `pciutils`, Python 3.8 or later, root, and this repository (or just `tools/rivet_host.py`) |

> **Do not plug the PC's 6-pin PCIe power connector into J15.** It fits but has a different pinout, and UG1224 warns that it damages the board.

Turn Secure Boot off on the host. With it on, many Linux distributions lock down the kernel, and it then refuses the BAR access that `rivet_host.py` uses, even for root.

## 2. Build the image

On the lab PC, from the repository root, in `cmd.exe`:

```text
fpga\vcu118\create_project.cmd
fpga\vcu118\impl.cmd
```

Commit your changes before `create_project.cmd`: it stores the current commit in the image as BUILD_ID. `impl.cmd` ends with `PASS: bitstream timing closed`. The two files you need are in `fpga/vcu118/build/rivet_vcu118.runs/impl_1/`:

- `rivet_vcu118_ep.bit`, the bitstream
- `rivet_vcu118_ep.ltx`, the ILA probe names. Always use the one from the same build.

Check the ILA triggers against the probes file before going to the lab:

```text
vivado -mode batch -source fpga/vcu118/debug/check_ltx.tcl
```

## 3. Install the board

Do this with the host switched off and unplugged.

1. Set the mode switch **SW16** to JTAG: positions 1–4 = `0101` (M[2:0] = `101`). The factory setting `0001` loads from flash, and an old image in flash would come up first.
2. Leave the lane-size jumper **J7** on its default (pins 7–8, x16).
3. Plug the card into the slot, connect the adapter cable to **J15**, and connect USB from **J106** to the lab PC.
4. Set the board's power switch **SW1** to ON. The board now powers up with the host.

## 4. First power-on: JTAG, then rescan

This is the recommended method. The host boots without the card, so a problem in the image cannot stop it from booting.

### 4.1 Boot the host

Boot Linux. Note which devices are there before the card appears:

```sh
lspci -tv > before.txt
```

### 4.2 Program the FPGA

On the lab PC, start Vivado from the repository root and use its Tcl console:

```tcl
open_hw_manager
connect_hw_server
open_hw_target
set dev [lindex [get_hw_devices xcvu9p*] 0]
current_hw_device $dev
set run fpga/vcu118/build/rivet_vcu118.runs/impl_1
set_property PROGRAM.FILE $run/rivet_vcu118_ep.bit $dev
set_property PROBES.FILE  $run/rivet_vcu118_ep.ltx $dev
program_hw_devices $dev
refresh_hw_device $dev
```

`refresh_hw_device` should find one ILA. It runs on the PIPE clock, so it answers only while the host supplies the reference clock.

### 4.3 Read the LEDs

The user LEDs, `GPIO_LED_0` to `GPIO_LED_7`, are DS7, DS6, DS8, DS9, DS10, DS12, DS13, DS18 in that order.

| LED | Reference | Meaning |
|---|---|---|
| — | DS34 | FPGA done (driven by the board, not by the image) |
| 0 | DS7 | Link up |
| 1 | DS6 | PHY out of reset |
| 2 | DS8 | Heartbeat of the PIPE clock: about 7 flashes a second at Gen1, 15 at Gen2 |
| 7:3 | DS18, DS13, DS12, DS10, DS9 | LTSSM state, bits 4:0 |

Expected, in order:

| Stage | 0 | 1 | 2 | 7:3 |
|---|---|---|---|---|
| Programmed, PHY starting | off | off | off or flashing | `00000` |
| Training | off | on | about 7 Hz | changing |
| **Link up at Gen2** | **on** | **on** | **about 15 Hz** | **`10000`: only LED 7 (DS18) lit** |

Training takes well under a second, so in practice you see the last row at once. If you do not, note the LEDs and go to [section 7](#7-when-it-does-not-work).

### 4.4 Find the card from the host

```sh
echo 1 | sudo tee /sys/bus/pci/rescan
sudo lspci -d 10ee:a5e0 -vvv
```

Look for:

| Line | Expected |
|---|---|
| First line | `Processing accelerators`, device `10ee:a5e0`, `rev 01` |
| `Region 0` | `Memory at ... (32-bit, non-prefetchable) [size=64K]`. It must have an address, not `unassigned`. `[disabled]` is normal here: no driver has turned memory access on yet, and `rivet_host.py` does it |
| `LnkCap` | `Speed 5GT/s, Width x4` |
| `LnkSta` | **`Speed 5GT/s, Width x4`** |
| `DevSta` | `CorrErr-`, `NonFatalErr-`, `FatalErr-`. `UnsupReq+` alone is normal after a bus scan |

`10ee:a5e0` is an ID for lab use only. Some versions of the PCI ID list show it as an unnamed Xilinx device.

### 4.5 Test BAR0

```sh
sudo python3 tools/rivet_host.py info
sudo python3 tools/rivet_host.py memtest
sudo python3 tools/rivet_host.py info
```

`info` should print:

- `BUILD_ID` and `BUILD_DATE` of the image you built
- `LINK  up, L0, 5.0 GT/s`
- all error counters 0. `CNT_RECOVERY` is not 0: the change from Gen1 to Gen2 goes through Recovery. `CNT_RXERR` can pick up a few counts while the link trains

`memtest` should print `PASS: 1024 bytes, 35 patterns`. The second `info` should show the same counters as the first. If errors grow during `memtest`, the link works but is not clean ([section 7.6](#76-counters-grow)).

Clear the counters and leave the link up for an hour, then look again:

```sh
sudo python3 tools/rivet_host.py clear
```

**The first bring-up is done when:** the link is at 5 GT/s x4, `memtest` passes, no error counter grows in that hour, and the card is found again after a warm reboot of the host.

### 4.6 Program a new image later

Take the card off the bus first. Reprogramming drops the link, and some hosts treat that as a fatal error.

```sh
echo 1 | sudo tee /sys/bus/pci/devices/0000:01:00.0/remove    # use the address lspci shows
```

Program the FPGA, then rescan as in 4.4. If the card had an address before, it gets one again.

A **warm reboot** keeps the FPGA programmed, because the board keeps its 12 V supply. The BIOS then finds the card itself. A power cycle clears the FPGA.

## 5. Loading from flash

Use this once the JTAG method works. The card is then there at every power-on.

**Why time matters.** The FPGA starts empty at power-on, and the host may look for cards as early as 100 ms after it releases PERST#. If the image is not loaded by then, the host may not find the card until the next rescan or warm reboot. The image is therefore compressed and loads from both Quad SPI flashes at once, 8 bits wide, with the board's 90 MHz clock. The compressed image is about 23 MB, so loading takes about 0.26 s (calculated from the size and clock, not measured). That is longer than 100 ms. A PC's BIOS usually takes longer than the load does before it looks for cards, but this has not been measured. If the card is missing after a cold start and appears after a warm reboot, the load was too late.

1. Make the two flash files, one for each device (Vivado Tcl console):

   ```tcl
   set run fpga/vcu118/build/rivet_vcu118.runs/impl_1
   write_cfgmem -force -format mcs -interface SPIx8 -size 256 \
     -loadbit "up 0x0 $run/rivet_vcu118_ep.bit" -file $run/rivet_vcu118_ep.mcs
   ```

   This writes `rivet_vcu118_ep_primary.mcs` and `rivet_vcu118_ep_secondary.mcs`.
2. In the hardware manager, right-click the device, choose **Add Configuration Memory Device**, and pick `mt25qu01g-spi-x1_x2_x4_x8`.
3. Give it both files, with erase, program, and verify on. This replaces the image in the FPGA while it runs, so take the card off the bus first (4.6).
4. Shut the host down. Set **SW16** to `0001` (M[2:0] = `001`, master SPI).
5. Power on. DS34 (FPGA done) should light almost at once, and the card should be in `lspci` without a rescan.

## 6. Tools for finding a fault

**Debug page.** `rivet_host.py info` needs a working link. The page is reset only by the CPU_RESET button (SW5), so after a link drop and recovery it still holds the counters and the last eight LTSSM states. The registers are listed in the [board README](../fpga/vcu118/README.md#debug-page).

**ILA.** Works without a link, but needs the host's reference clock and the PHY out of reset. After programming, source one trigger in the Vivado Tcl console:

| Script in `fpga/vcu118/debug/` | Fires when |
|---|---|
| `trig_stuck_polling.tcl` | The link has been in Polling for 134 ms |
| `trig_stuck_config.tcl` | The link has been in Configuration for 134 ms |
| `trig_recovery_loop.tcl` | The link enters Recovery for the 16th time |
| `trig_link_drop.tcl` | Link up falls |

To trigger on any data link event (bad TLP, NAK, replay; bit order in the [board README](../fpga/vcu118/README.md#link-ila)):

```tcl
source fpga/vcu118/debug/ila_common.tcl
rivet_ila_arm {{ila_dl_event neq5'h00}} 4096
```

Wait for the trigger and save the capture:

```tcl
wait_on_hw_ila -timeout 1 [get_hw_ilas]
write_hw_ila_data -force capture.ila [upload_hw_ila_data [get_hw_ilas]]
```

The timeout is in minutes. While PERST# is low, for example during a reboot, the ILA stops answering. Run `refresh_hw_device` and source the trigger again.

**LTSSM codes on LEDs 7:3**

| LEDs 7:3 | State | LEDs 7:3 | State |
|---|---|---|---|
| `00000` | Detect.Quiet (or Disabled) | `00101`–`01010` | Configuration |
| `00001` | Detect.Active | `01011`–`01110` | Recovery |
| `00010` | Polling.Active | `10000` | L0 |
| `00011` | Polling.Compliance | `10111`, `11000` | L1 |
| `00100` | Polling.Configuration | `11001` | L2 (host is shutting down) |

The LEDs show five of the six state bits. The ILA and the debug page have all six.

## 7. When it does not work

Find the first symptom that matches, and work down its list. Before changing anything, write down the LEDs, the `info` output if there is any, and the ILA capture.

### 7.1 No LEDs, or the PHY never leaves reset

| You see | Likely cause | Check |
|---|---|---|
| DS34 (done) is off | The FPGA is not programmed | DS20 and DS26 show 12 V at J15 and after SW1. Is SW16 right for the method you use? Program again and read the Vivado log |
| DS34 on, LED 1 (DS6) off, LED 2 (DS8) dark | No clock, or held in reset | Is the host on? The clock and PERST# both come from the slot. Reseat the card. Try another slot: some hosts switch off the clock of a slot that was empty at boot, and a warm reboot turns it on |
| LED 1 off, LED 2 flashing | The PHY has a clock but does not finish its reset | Press CPU_RESET (SW5) once. If it stays, the GT PLL is not locking: suspect the reference clock |
| Vivado finds no ILA | The PIPE clock is not running, or the wrong `.ltx` | LED 2 must flash. Then `refresh_hw_device` |

### 7.2 Link does not come up

LED 1 is on, LED 0 is off. Read the state on LEDs 7:3.

| Stuck in | Meaning | Capture and check |
|---|---|---|
| Detect (`00000`, `00001`) | No receiver found on any lane | The host port may be off: rescan, or warm reboot. Reseat the card. In the ILA, `ila_phystatus` must pulse after each detect, and `ila_rxstatus` must read `3` (receiver present) for each lane at that moment |
| Polling (`00010`–`00100`) | A receiver is there, but training sets are not understood | `trig_stuck_polling.tcl`. `ila_rxelecidle` = `F`: the host sends nothing. `ila_rxvalid` low, or `ila_rxstatus` of 4 or more: the receiver has no symbol lock. Good RxValid on all lanes and still stuck: keep the capture, this is likely a controller fault |
| Polling.Compliance (`00011`) | A lane saw a receiver but no training sets left Electrical Idle | As above. A dirty or badly seated connector is the usual cause |
| Configuration (`00101`–`01010`) | Lanes cannot agree on link and lane numbers | `trig_stuck_config.tcl`. Look for one lane with RxValid low |
| Moving between Detect and Polling or Configuration | Training starts and times out each time | The two rows above, for the last state before it returns to Detect |
| Recovery (`01011`–`01110`), over and over | The link reaches L0 and loses it | `trig_recovery_loop.tcl`, then 7.4 for the Gen1 test |

### 7.3 Link up, but the card is not in `lspci`

LED 0 is on and only LED 7 of the state LEDs is lit.

1. Rescan (4.4). Nothing happens on its own when the FPGA is programmed after boot.
2. Look at `sudo dmesg | tail -50` and `lspci -tv`. If the host's root port for that slot is not listed, the BIOS turned it off because the slot was empty: do a **warm reboot**.
3. If the root port is listed, stop it from sleeping and rescan. `00:01.0` stands for the root port's address:

   ```sh
   echo on | sudo tee /sys/bus/pci/devices/0000:00:01.0/power/control
   echo 1 | sudo tee /sys/bus/pci/rescan
   ```

4. Still missing: configuration requests are not being answered. Arm `trig_link_drop.tcl`, rescan, and see whether the link drops. If it does not, use the data link event trigger (section 6) to see whether the requests arrive damaged.

**Listed, but `Region 0` has no address** (`unassigned`, or `dmesg` says `can't assign; no space`): the slot was empty at boot, so its bridge has no memory window. Do a warm reboot. If that does not help, boot Linux with `pci=realloc`.

### 7.4 The link is slower or narrower than Gen2 x4

| `LnkSta` | Check |
|---|---|
| Speed 2.5GT/s | Is the port or the BIOS limited to Gen1? See `LnkCap` and `LnkCtl2` of the root port. Read `CNT_RECOVERY` and the LTSSM history. `Recovery.Speed` is there once after a good change too. Two of them, with 24 ms in `Recovery.RcvrLock` between them, mean the link did not hold at Gen2 and Rivet went back to Gen1. None means the host never asked for Gen2. Capture with `trig_recovery_loop.tcl` |
| Width x1 or x2 | Does the slot have 4 lanes? See `LnkCap` of the root port. If it does, a lane failed in training. In the ILA, find the lane whose `ila_rxvalid` is low or whose `ila_rxstatus` shows errors. Reseat the card, then try another slot. If the bad lane number stays with the slot, it is the host. If it stays with the card, it is the board or the image |

If the link does not lock at Gen2, Rivet returns to Gen1 by itself and does not ask for Gen2 again; the host can. To hold the link at Gen1 and see whether only Gen2 has the problem, set the root port's target speed and retrain:

```sh
sudo setpci -s 00:01.0 CAP_EXP+30.w=0001:000f    # Link Control 2: target 2.5 GT/s
sudo setpci -s 00:01.0 CAP_EXP+10.w=0020:0020    # Link Control: retrain
```

Use `0002:000f` in the first command to go back to Gen2.

### 7.5 BAR0 errors

| `rivet_host.py` says | Meaning | Do |
|---|---|---|
| `no 10ee:a5e0 device found` | Not enumerated | 7.3 |
| `Operation not permitted`, although you are root | Kernel lockdown | Turn Secure Boot off |
| `BAR0 reads all ones` | Reads are not completed: the link is down, or the FPGA was reprogrammed | LED 0. If it is on, remove the device and rescan (4.6) |
| `no debug page: ID reads ...` | BAR0 answers, but with the wrong data | Is it the Gen2 image? Compare `BUILD_ID` with your commit. If the image is right, keep the value it read: this is a data fault |
| `FAIL: ... wrote ... read ...` | Memory data is wrong | Run it three times. The same address or bit each time points to the design. Random places point to the link: run `info`, then 7.6 |
| The host stops responding on a read | A request got no completion | Power cycle. Arm the data link event trigger (section 6) before trying again |

### 7.6 Counters grow

| Counter | Meaning | Look at |
|---|---|---|
| `CNT_RXERR` | 8b/10b, elastic buffer, or disparity errors from the PHY | Signal quality. The ILA shows which lane, in `ila_rxstatus` |
| `CNT_LCRC_ERR` and `CNT_NAK_TX` | TLPs from the host arrive damaged | With `CNT_RXERR`: signal quality. Without it: suspect the receive path in the controller |
| `CNT_NAK_RX` | The host received damaged TLPs from the card | Transmit path or signal quality. See the root port's error counters with `lspci -vvv` |
| `CNT_REPLAY` without `CNT_NAK_RX` | The replay timer ran out: Acks are late or lost | Capture with the data link event trigger (section 6). Bit 3 is the replay |
| `CNT_REPLAY_ROLL` | Four replays in a row did not help, and the link retrained | The counters above |
| `CNT_RECOVERY` | The link retrains | `trig_recovery_loop.tcl` |
| `CNT_LINK_DOWN` | The link was lost | Expected at every host reboot. Otherwise `trig_link_drop.tcl` |

Test at Gen1 (7.4). If the errors stop there, it is most likely signal quality and not the protocol.

## 8. What to record

Save these for every attempt, good or bad. They are also what to attach to a GitHub issue.

- `BUILD_ID` and the board revision
- host model, slot, and `uname -r`
- the LEDs
- `sudo lspci -vvv` of the card **and** of its root port, and `lspci -tv`
- `rivet_host.py info`, before and after `memtest`
- `sudo dmesg`
- the ILA capture (`.ila`) and which trigger it was

## 9. What simulation could not show

If something fails here first, it is not a surprise:

- the real transceiver: signal quality, clock recovery, receiver detection, and the PHY's reset on silicon
- the speed change to Gen2 on the real transceiver. The routed netlist makes the change in simulation, but with a behavioral model of the PHY
- the full-length link timers. Board-level simulation shortens them
- a real BIOS, its timing, and a real root port
- loading from flash

The full list of differences between the simulated board image and this one is in [verification.md](verification.md#board-netlist-against-the-pg213-root-port).

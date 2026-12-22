#!/usr/bin/env python3
# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
"""Check a Rivet Endpoint card from a Linux host, through BAR0 in sysfs.

  sudo python3 tools/rivet_host.py info      link state and error counters
  sudo python3 tools/rivet_host.py memtest   write and read back the 1 KiB memory
  sudo python3 tools/rivet_host.py clear     clear the counters and history

memtest overwrites the card's memory. Exit status: 0 good, 1 the memory test
failed, 2 the card cannot be used. Needs Python 3.8 and no driver.
"""

import argparse
import ctypes
import mmap
import os
import re
import sys

SYSFS = "/sys/bus/pci/devices"
VENDOR, DEVICE = 0x10EE, 0xA5E0

MEM_BYTES = 0x400      # PIO memory at BAR0 offset 0
BAR_BYTES = 0x8100     # through the end of the debug page
ALL_ONES = 0xFFFFFFFF  # what a read returns when the card does not answer
ID_RIVT = 0x52495654

REGS = {
    "ID": 0x8000, "BUILD_ID": 0x8004, "BUILD_DATE": 0x8008, "LINK": 0x800C,
    "LTSSM_HIST0": 0x8010, "LTSSM_HIST1": 0x8014,
    "CNT_RECOVERY": 0x8018, "CNT_RXERR": 0x801C, "CNT_LCRC_ERR": 0x8020,
    "CNT_NAK_TX": 0x8024, "CNT_NAK_RX": 0x8028, "CNT_REPLAY": 0x802C,
    "CNT_REPLAY_ROLL": 0x8030, "CNT_LINK_DOWN": 0x8034, "CLEAR": 0x803C,
}

LTSSM = {
    0x00: "Detect.Quiet", 0x01: "Detect.Active",
    0x02: "Polling.Active", 0x03: "Polling.Compliance", 0x04: "Polling.Configuration",
    0x05: "Configuration.Linkwidth.Start", 0x06: "Configuration.Linkwidth.Accept",
    0x07: "Configuration.Lanenum.Accept", 0x08: "Configuration.Lanenum.Wait",
    0x09: "Configuration.Complete", 0x0A: "Configuration.Idle",
    0x0B: "Recovery.RcvrLock", 0x0C: "Recovery.Speed", 0x0D: "Recovery.RcvrCfg",
    0x0E: "Recovery.Idle", 0x10: "L0", 0x15: "Tx_L0s", 0x17: "L1.Entry", 0x18: "L1.Idle",
    0x19: "L2.Idle", 0x20: "Disabled",
    0x21: "Loopback.Entry", 0x22: "Loopback.Active", 0x23: "Loopback.Exit",
    0x24: "Loopback.Exit timeout", 0x27: "Hot Reset",
    0x28: "Recovery.Equalization phase 0", 0x29: "Recovery.Equalization phase 1",
    0x2A: "Recovery.Equalization phase 2", 0x2B: "Recovery.Equalization phase 3",
}
RATES = {0: "2.5 GT/s", 1: "5.0 GT/s", 2: "8.0 GT/s", 3: "16.0 GT/s"}


class HostError(Exception):
    """The card is missing, is not a Rivet card, or does not answer."""


# ---- finding and opening the card ------------------------------------------

def read_id(bdf, name):
    with open(os.path.join(SYSFS, bdf, name)) as f:
        return int(f.read(), 16)


def is_rivet(bdf):
    return read_id(bdf, "vendor") == VENDOR and read_id(bdf, "device") == DEVICE


def find_device():
    found = [bdf for bdf in sorted(os.listdir(SYSFS)) if is_rivet(bdf)]
    if not found:
        raise HostError("no %04x:%04x device found. If the FPGA was programmed after the host "
                        "booted, run: echo 1 | sudo tee /sys/bus/pci/rescan" % (VENDOR, DEVICE))
    if len(found) > 1:
        raise HostError("more than one card, choose one with --bdf: " + ", ".join(found))
    return found[0]


def check_bdf(text):
    m = re.fullmatch(r"(?:([0-9a-fA-F]{4,8}):)?([0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-7])", text)
    if not m:
        raise HostError("%r is not a PCI address like 0000:01:00.0" % text)
    bdf = ("%s:%s" % (m.group(1) or "0000", m.group(2))).lower()
    if not os.path.isdir(os.path.join(SYSFS, bdf)):
        raise HostError("no PCI device at %s" % bdf)
    return bdf


class Bar:
    """BAR0, in 32-bit accesses only: the debug page answers one DW per read."""

    def __init__(self, bdf):
        # Checked here, so that no path can write into another card's BAR.
        if not is_rivet(bdf):
            raise HostError("%s is %04x:%04x, not a Rivet card (%04x:%04x)" % (
                bdf, read_id(bdf, "vendor"), read_id(bdf, "device"), VENDOR, DEVICE))
        path = os.path.join(SYSFS, bdf, "resource0")
        size = os.stat(path).st_size
        if size < BAR_BYTES:
            raise HostError("BAR0 of %s is %d bytes, expected at least %d" % (bdf, size, BAR_BYTES))
        # With no driver bound, memory decoding stays off until this is 1.
        enable = os.path.join(SYSFS, bdf, "enable")
        with open(enable) as f:
            enabled = int(f.read()) != 0
        if not enabled:
            with open(enable, "w") as f:
                f.write("1")
        fd = os.open(path, os.O_RDWR | getattr(os, "O_SYNC", 0))
        try:
            self._map = mmap.mmap(fd, size)
        finally:
            os.close(fd)
        self._dw = (ctypes.c_uint32 * (size // 4)).from_buffer(self._map)

    def read32(self, off):
        return self._dw[off // 4]

    def write32(self, off, val):
        self._dw[off // 4] = val

    def close(self):
        self._dw = None   # the map cannot close while the array points into it
        self._map.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def check_alive(bar):
    """The debug ID. All ones means that reads are not completing."""
    ident = bar.read32(REGS["ID"])
    if ident == ALL_ONES:
        raise HostError("BAR0 reads all ones: the card does not answer. The link may be down, or "
                        "the FPGA was reprogrammed: remove the device and rescan the bus")
    return ident


# ---- commands --------------------------------------------------------------

def state_name(code):
    return LTSSM.get(code, "unknown state 0x%02x" % code)


def cmd_info(bar):
    ident = check_alive(bar)
    if ident != ID_RIVT:
        raise HostError("no debug page: ID reads 0x%08x, expected 0x%08x. Only the Gen2 image "
                        "has one" % (ident, ID_RIVT))
    reg = {name: bar.read32(off) for name, off in REGS.items() if name != "CLEAR"}

    def show(name, text):
        print("%-32s %s" % (name, text))

    date = "%08x" % reg["BUILD_DATE"]
    link = reg["LINK"]
    rate = (link >> 9) & 7
    hist = [(reg[r] >> s) & 0x3F for r in ("LTSSM_HIST0", "LTSSM_HIST1") for s in (0, 8, 16, 24)]
    show("BUILD_ID", "%08x" % reg["BUILD_ID"])
    show("BUILD_DATE", "%s-%s-%s" % (date[:4], date[4:6], date[6:]))
    show("LINK", "%s, %s, %s" % ("up" if link & 0x100 else "down", state_name(link & 0x3F),
                                 RATES.get(rate, "unknown rate %d" % rate)))
    # Entries not used since the last clear read 0, which is Detect.Quiet.
    show("LTSSM history (newest first)", ", ".join(state_name(h) for h in hist))
    for name, val in reg.items():
        if name.startswith("CNT_"):
            show(name, "%d%s" % (val, " (saturated)" if val == ALL_ONES else ""))
    return 0


def cmd_memtest(bar):
    check_alive(bar)
    offsets = range(0, MEM_BYTES, 4)
    patterns = [("all zeros", lambda off: 0), ("all ones", lambda off: ALL_ONES)]
    for bit in range(32):
        patterns.append(("walking one, step %d" % bit,
                         lambda off, bit=bit: 1 << ((bit + off // 4) % 32)))
    patterns.append(("address as data", lambda off: off))
    for name, value in patterns:
        for off in offsets:
            bar.write32(off, value(off))
        for off in offsets:
            got = bar.read32(off)
            if got != value(off):
                print("FAIL: %s, BAR0 + 0x%04x: wrote 0x%08x, read 0x%08x" % (
                    name, off, value(off), got), file=sys.stderr)
                return 1
    check_alive(bar)
    print("PASS: %d bytes, %d patterns" % (MEM_BYTES, len(patterns)))
    return 0


def cmd_clear(bar):
    check_alive(bar)
    bar.write32(REGS["CLEAR"], 1)
    bar.read32(REGS["ID"])   # a read pushes the posted write to the card
    print("counters and history cleared")
    return 0


COMMANDS = {"info": cmd_info, "memtest": cmd_memtest, "clear": cmd_clear}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bdf", help="PCI address, for example 0000:01:00.0 (default: find the card)")
    ap.add_argument("command", choices=sorted(COMMANDS))
    args = ap.parse_args(argv)
    try:
        bdf = check_bdf(args.bdf) if args.bdf else find_device()
        with Bar(bdf) as bar:
            return COMMANDS[args.command](bar)
    except HostError as e:
        print("error: %s" % e, file=sys.stderr)
    except PermissionError as e:
        print("error: %s. Run as root (sudo)" % e, file=sys.stderr)
    except OSError as e:
        print("error: %s" % e, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())

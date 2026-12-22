#!/usr/bin/env python3
# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
"""Tests for rivet_host.py on a fake sysfs tree. No hardware needed.

Run from the repository root:  python3 -m unittest tools/test_rivet_host.py
"""

import contextlib
import io
import os
import re
import struct
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import rivet_host  # noqa: E402

BDF = "0000:01:00.0"
BAR_SIZE = 0x10000


class HostTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = tmp.name
        patcher = mock.patch.object(rivet_host, "SYSFS", self.root)
        patcher.start()
        self.addCleanup(patcher.stop)

    # ---- fake devices ----------------------------------------------------
    def add(self, bdf=BDF, vendor="0x10ee", device="0xa5e0", enable="1", size=BAR_SIZE):
        d = os.path.join(self.root, bdf)
        os.makedirs(d)
        for name, text in (("vendor", vendor), ("device", device), ("enable", enable)):
            with open(os.path.join(d, name), "w") as f:
                f.write(text + "\n")
        with open(os.path.join(d, "resource0"), "wb") as f:
            f.write(b"\0" * size)
        return d

    def bar_path(self, bdf=BDF):
        return os.path.join(self.root, bdf, "resource0")

    def raw(self, bdf=BDF):
        with open(self.bar_path(bdf), "rb") as f:
            return f.read()

    def poke(self, regs, bdf=BDF):
        with open(self.bar_path(bdf), "r+b") as f:
            for off, val in regs.items():
                f.seek(off)
                f.write(struct.pack("<I", val))

    def peek(self, off, bdf=BDF):
        with open(self.bar_path(bdf), "rb") as f:
            f.seek(off)
            return struct.unpack("<I", f.read(4))[0]

    def run_cli(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = rivet_host.main(list(argv))
        return rc, out.getvalue(), err.getvalue()

    GOOD = {
        0x8000: 0x52495654, 0x8004: 0x9FC1C8F0, 0x8008: 0x20261222,
        0x800C: 0x00000310,              # L0, link up, rate 1
        0x8010: 0x100E0D0B,              # newest RcvrLock ... oldest L0
        0x8014: 0x0A090807,
        0x8018: 3, 0x801C: 4, 0x8020: 5, 0x8024: 6, 0x8028: 7,
        0x802C: 8, 0x8030: 9, 0x8034: 0xFFFFFFFF,
    }

    # ---- finding the card ------------------------------------------------
    def test_finds_the_only_card(self):
        self.add("0000:00:1f.0", vendor="0x8086", device="0x1234")
        self.add("0000:02:00.0", vendor="0x10ee", device="0x9038")
        self.add()
        self.assertEqual(rivet_host.find_device(), BDF)

    def test_no_card(self):
        self.add("0000:00:1f.0", vendor="0x8086", device="0x1234")
        rc, _, err = self.run_cli("info")
        self.assertEqual(rc, 2)
        self.assertIn("no 10ee:a5e0 device", err)
        self.assertIn("rescan", err)

    def test_two_cards_need_bdf(self):
        self.add()
        self.add("0000:02:00.0")
        self.poke(self.GOOD, "0000:02:00.0")
        rc, _, err = self.run_cli("info")
        self.assertEqual(rc, 2)
        self.assertIn(BDF, err)
        self.assertIn("0000:02:00.0", err)
        rc, _, _ = self.run_cli("--bdf", "0000:02:00.0", "info")
        self.assertEqual(rc, 0)

    def test_short_bdf(self):
        self.add()
        self.poke(self.GOOD)
        self.assertEqual(self.run_cli("--bdf", "01:00.0", "info")[0], 0)

    def test_bad_bdf(self):
        for bdf in ("../../etc", "0000:01:00", "0000:03:00.0"):
            rc, _, err = self.run_cli("--bdf", bdf, "info")
            self.assertEqual(rc, 2, bdf)
            self.assertIn(bdf, err)

    # ---- never touch another card ----------------------------------------
    def test_refuses_other_cards(self):
        for vendor, device in (("0x8086", "0xa5e0"), ("0x10ee", "0x9038")):
            with self.subTest(vendor=vendor, device=device):
                bdf = "0000:0%d:00.0" % (3 if vendor == "0x8086" else 4)
                self.add(bdf, vendor=vendor, device=device, enable="0")
                before = self.raw(bdf)
                for cmd in ("info", "memtest", "clear"):
                    rc, _, err = self.run_cli("--bdf", bdf, cmd)
                    self.assertEqual(rc, 2)
                    self.assertIn("not a Rivet card", err)
                self.assertEqual(self.raw(bdf), before)
                with open(os.path.join(self.root, bdf, "enable")) as f:
                    self.assertEqual(f.read().strip(), "0")

    # ---- device state ----------------------------------------------------
    def test_enables_a_disabled_device(self):
        d = self.add(enable="0")
        self.poke(self.GOOD)
        self.assertEqual(self.run_cli("info")[0], 0)
        with open(os.path.join(d, "enable")) as f:
            self.assertEqual(f.read().strip(), "1")

    def test_leaves_an_enabled_device_alone(self):
        d = self.add(enable="1")
        self.poke(self.GOOD)
        path = os.path.join(d, "enable")
        os.utime(path, (1, 1))
        self.assertEqual(self.run_cli("info")[0], 0)
        self.assertEqual(os.stat(path).st_mtime, 1)

    def test_bar_too_small(self):
        self.add(size=0x1000)
        rc, _, err = self.run_cli("info")
        self.assertEqual(rc, 2)
        self.assertIn("BAR0", err)

    def test_permission_denied(self):
        self.add()
        with mock.patch.object(rivet_host.os, "open", side_effect=PermissionError(13, "denied")):
            rc, _, err = self.run_cli("info")
        self.assertEqual(rc, 2)
        self.assertIn("root", err)

    def test_dead_link_reads_all_ones(self):
        self.add()
        with open(self.bar_path(), "wb") as f:
            f.write(b"\xff" * BAR_SIZE)
        for cmd in ("info", "memtest", "clear"):
            rc, out, err = self.run_cli(cmd)
            self.assertEqual(rc, 2, cmd)
            self.assertIn("all ones", err)
            self.assertNotIn("PASS", out)

    # ---- info ------------------------------------------------------------
    def test_info(self):
        self.add()
        self.poke(self.GOOD)
        rc, out, _ = self.run_cli("info")
        self.assertEqual(rc, 0)
        self.assertRegex(out, r"BUILD_ID\s+9fc1c8f0")
        self.assertRegex(out, r"BUILD_DATE\s+2026-12-22")
        self.assertRegex(out, r"LINK\s+up, L0, 5\.0 GT/s")
        self.assertRegex(out, r"LTSSM history \(newest first\)\s+Recovery\.RcvrLock, Recovery\.RcvrCfg, "
                              r"Recovery\.Idle, L0, Configuration\.Lanenum\.Accept")
        for name, val in (("CNT_RECOVERY", 3), ("CNT_RXERR", 4), ("CNT_LCRC_ERR", 5),
                          ("CNT_NAK_TX", 6), ("CNT_NAK_RX", 7), ("CNT_REPLAY", 8),
                          ("CNT_REPLAY_ROLL", 9)):
            self.assertRegex(out, r"%s\s+%d\b" % (name, val))
        self.assertRegex(out, r"CNT_LINK_DOWN\s+4294967295 \(saturated\)")

    def test_info_link_down_and_unknown_codes(self):
        self.add()
        self.poke({**self.GOOD, 0x800C: 0x00000E3F})
        rc, out, _ = self.run_cli("info")
        self.assertEqual(rc, 0)
        self.assertRegex(out, r"LINK\s+down, unknown state 0x3f, unknown rate 7")

    def test_info_without_debug_page(self):
        self.add()
        rc, _, err = self.run_cli("info")
        self.assertEqual(rc, 2)
        self.assertIn("no debug page", err)

    # ---- memtest ---------------------------------------------------------
    def test_memtest_passes_and_stays_in_the_memory(self):
        self.add()
        self.poke({**self.GOOD, 0x400: 0xCAFEF00D})
        rc, out, _ = self.run_cli("memtest")
        self.assertEqual(rc, 0)
        self.assertIn("PASS", out)
        self.assertEqual(self.peek(0x400), 0xCAFEF00D)
        for off, val in self.GOOD.items():
            self.assertEqual(self.peek(off), val)

    def test_memtest_patterns(self):
        self.add()
        seen = {}
        real = rivet_host.Bar.write32

        def spy(bar, off, val):
            seen.setdefault(off, set()).add(val)
            real(bar, off, val)

        with mock.patch.object(rivet_host.Bar, "write32", spy):
            self.assertEqual(self.run_cli("memtest")[0], 0)
        self.assertEqual(sorted(seen), list(range(0, 0x400, 4)))
        for off, vals in seen.items():
            self.assertLessEqual({0, 0xFFFFFFFF, off} | {1 << b for b in range(32)}, vals)

    def test_memtest_reports_one_bad_byte(self):
        self.add()
        real = rivet_host.Bar.write32

        def bad(bar, off, val):
            real(bar, off, val ^ 0x00010000 if (off == 0x124 and val == 0xFFFFFFFF) else val)

        with mock.patch.object(rivet_host.Bar, "write32", bad):
            rc, out, err = self.run_cli("memtest")
        self.assertEqual(rc, 1)
        self.assertNotIn("PASS", out)
        self.assertIn("all ones", err)
        self.assertIn("0x0124", err)
        self.assertIn("0xffffffff", err)
        self.assertIn("0xfffeffff", err)

    def test_memtest_finds_aliased_addresses(self):
        self.add()
        w, r = rivet_host.Bar.write32, rivet_host.Bar.read32
        with mock.patch.object(rivet_host.Bar, "write32", lambda b, o, v: w(b, o & ~0x200, v)), \
             mock.patch.object(rivet_host.Bar, "read32", lambda b, o: r(b, o & ~0x200)):
            self.assertEqual(self.run_cli("memtest")[0], 1)

    # ---- clear -----------------------------------------------------------
    def test_clear_writes_only_clear(self):
        self.add()
        self.poke(self.GOOD)
        before = self.raw()
        self.assertEqual(self.run_cli("clear")[0], 0)
        after = self.raw()
        diff = {i & ~3 for i in range(BAR_SIZE) if before[i] != after[i]}
        self.assertEqual(diff, {0x803C})

    # ---- the tables match the RTL ----------------------------------------
    def test_ltssm_names_match_rtl(self):
        with open(os.path.join(HERE, "..", "rtl", "pcie_ctrl", "rivet_pkg.sv"), encoding="utf-8") as f:
            codes = {int(m, 16) for m in re.findall(r"RIVET_LTSSM_\w+\s*=\s*6'h([0-9A-Fa-f]+)", f.read())}
        self.assertTrue(codes)
        self.assertEqual(set(rivet_host.LTSSM), codes)

    def test_registers_match_rtl(self):
        with open(os.path.join(HERE, "..", "fpga", "common", "rivet_dbg_regs.sv"), encoding="utf-8") as f:
            head = f.read().split("module rivet_dbg_regs")[0]
        rtl = {name: 0x8000 + 4 * int(i) for i, name in re.findall(r"\b(\d+) ([A-Z][A-Z_0-9]+)\b", head)
               if int(i) < 16}
        self.assertEqual(len(rtl), 15)
        self.assertEqual(rivet_host.REGS, rtl)


if __name__ == "__main__":
    unittest.main()

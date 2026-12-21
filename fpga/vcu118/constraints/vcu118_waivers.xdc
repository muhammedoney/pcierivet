# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Waived methodology checks for the VCU118 images. Each one comes from the
# constraints of the AMD PG239 PHY IP (pcie_phy_0), not from this design, and
# is safe for the reason given. report_methodology and report_cdc in
# fpga/vcu118/sweep_impl.tcl show what is left.

# TIMING-1 / TIMING-3 (txoutclk): ip_pcie_phy.xdc creates txoutclk at 4 ns on
# every GTYE4 TXOUTCLK pin, where Vivado would derive the GT's own waveform.
# The fabric is clocked only from the BUFG_GT outputs behind it (pipe_clk,
# user_clk), whose fastest rate is 250 MHz (Gen2), so 4 ns times every fabric
# path at its worst case. No fabric flop is clocked by TXOUTCLK itself.
create_waiver -type METHODOLOGY -id {TIMING-1} \
  -objects [get_pins -hierarchical -filter {NAME =~ *GTYE4_CHANNEL_PRIM_INST/TXOUTCLK}] \
  -description {PG239 IP constrains txoutclk at the 250 MHz fabric worst case on TXOUTCLK}
create_waiver -type METHODOLOGY -id {TIMING-3} \
  -objects [get_pins -hierarchical -filter {NAME =~ *GTYE4_CHANNEL_PRIM_INST/TXOUTCLK}] \
  -description {PG239 IP constrains txoutclk at the 250 MHz fabric worst case on TXOUTCLK}

# TIMING-3 (intclk): ip_pcie_phy.xdc creates the 1 MHz intclk on the output of
# bufg_gt_intclk. It clocks only the IP's own slow reset and DRP sequencing,
# which the IP declares asynchronous to every other clock.
create_waiver -type METHODOLOGY -id {TIMING-3} \
  -objects [get_pins -hierarchical -filter {NAME =~ *phy_clk_i/bufg_gt_intclk/O}] \
  -description {PG239 IP intclk on its own BUFG_GT; IP-internal sequencing only}

# TIMING-54: pcie_phy_0_late.xdc declares the 100 MHz reference clock
# (sys_clk) asynchronous to txoutclk and to intclk, scoped to the IP. Every
# sys_clk crossing in this design is inside the IP; report_cdc lists them as
# safe (asynchronous clock groups) with no unsafe or unknown endpoints.
create_waiver -type METHODOLOGY -id {TIMING-54} \
  -objects [get_clocks -quiet {sys_clk txoutclk intclk}] \
  -description {PG239 IP scoped clock groups between its reference clock and GT clocks}

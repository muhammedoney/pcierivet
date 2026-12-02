# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# DK-DEV-1SGX-H-A. refclk is the 100 MHz HCSL edge reference.
# PIPE pclk (125/250 MHz) comes from the H-tile fPLL and Native PHY;
# those IP files carry their own clocks.

create_clock -name refclk -period 10.000 [get_ports refclk]
derive_pll_clocks
derive_clock_uncertainty

set_false_path -from [get_ports perst_n]
set_false_path -to [get_ports {led[*]}]

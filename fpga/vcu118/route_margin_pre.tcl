# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Runs just before route_design (see route_margin.tcl). The router lengthens
# wires to fix hold and may use up any setup slack above zero to do it, even
# on a short register-to-register path. This extra setup uncertainty makes it
# keep that much slack. route_margin_post.tcl removes it again.
set_clock_uncertainty -setup 0.150 [get_clocks]

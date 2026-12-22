# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Runs after route_design (see route_margin.tcl): remove the extra setup
# uncertainty, so that the routed checkpoint has the real clock constraints.
# Vivado has already written the run's timing report by now, so write it again.
set_clock_uncertainty -setup 0 [get_clocks]
report_timing_summary -max_paths 10 -report_unconstrained \
  -file [get_property TOP [current_design]]_timing_summary_routed.rpt

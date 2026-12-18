// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4 with lane-to-lane skew {0, 4, 1, 3} symbols toward the DUT: the
// receiver must deskew and run traffic without Recovery.

class smoke_lane_skew_gen2_x4 extends rivet_phy_base_test;
  `uvm_component_utils(smoke_lane_skew_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    uvm_config_db#(int unsigned)::set(null, "*", "peer_skew_l0", 0);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_skew_l1", 4);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_skew_l2", 1);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_skew_l3", 3);
  endfunction

  function void check_phy();
    if (stat("chan_skew_lanes") != 3)
      `uvm_error(get_type_name(), $sformatf("Channel skewed %0d lanes, expected 3",
                 stat("chan_skew_lanes")))
  endfunction
endclass : smoke_lane_skew_gen2_x4

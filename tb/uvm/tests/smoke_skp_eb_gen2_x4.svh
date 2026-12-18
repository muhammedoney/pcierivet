// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4 behind a PHY elastic buffer that removes and adds SKP symbols, for
// 200 us of traffic: SKP sets of 3 and 5 symbols shift each lane by one
// symbol, and the receiver must keep framing without Recovery.

class smoke_skp_eb_gen2_x4 extends rivet_phy_base_test;
  `uvm_component_utils(smoke_skp_eb_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    uvm_config_db#(bit)::set(null, "*", "peer_eb_mode", 1'b1);
    soak_cycles = 50_000;   // 200 us at 250 MHz
  endfunction

  function void check_phy();
    if ((stat("chan_eb_added") == 0) || (stat("chan_eb_removed") == 0))
      `uvm_error(get_type_name(), $sformatf("Elastic buffer added %0d, removed %0d SKP",
                 stat("chan_eb_added"), stat("chan_eb_removed")))
  endfunction
endclass : smoke_skp_eb_gen2_x4

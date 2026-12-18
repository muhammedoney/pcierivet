// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4 with lanes 0 and 2 wired inverted: the DUT must set rxpolarity on
// exactly those lanes during Polling and train to x4.

class smoke_polarity_gen2_x4 extends rivet_phy_base_test;
  `uvm_component_utils(smoke_polarity_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    uvm_config_db#(bit [3:0])::set(null, "*", "peer_invert_mask", 4'b0101);
  endfunction

  function void check_phy();
    if (stat("chan_inv_syms") == 0)
      `uvm_error(get_type_name(), "Channel inverted no TS identifiers")
    if (env.ltssm_peer.vif.rxpolarity !== 4'b0101)
      `uvm_error(get_type_name(), $sformatf("pipe_rxpolarity=%04b, expected 0101",
                 env.ltssm_peer.vif.rxpolarity))
  endfunction
endclass : smoke_polarity_gen2_x4

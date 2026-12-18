// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4 against a root port with few posted credits (PH 2, PD 16) that
// returns them 2000 cycles after each TLP. The DUT sends 32 MemWr of 16 DW
// (4 data credits each). It must wait for credits: every write arrives in
// order, none exceeds the advertised limit, and the user side sees RQ
// back-pressure.

class smoke_credit_starve_gen2_x4 extends rivet_phy_base_test;
  `uvm_component_utils(smoke_credit_starve_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    uvm_config_db#(int unsigned)::set(null, "*", "peer_fc_ph", 2);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_fc_pd", 16);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_updatefc_delay", 2000);
    burst_n = 32;
    do_rd   = 1'b0;
  endfunction

  function void check_phy();
    if (stat("rq_stall_cyc") == 0)
      `uvm_error(get_type_name(), "RQ tready never went low while credits ran out")
  endfunction
endclass : smoke_credit_starve_gen2_x4

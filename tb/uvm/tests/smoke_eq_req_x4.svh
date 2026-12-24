// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Link equalization with a partner that asks for a preset, for coefficients,
// for two settings the DUT must reject, and for preset 8. The partner checks
// every answer (rivet_eq_model_pkg.sv), the test the coefficients the PHY ends
// up with. A PIPE margin message follows in L0.

class rivet_eq_req_test extends rivet_base_test;
  bit rc;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    lanes = 4;
    uvm_config_db#(int unsigned)::set(this, "*", "lanes", lanes);
    uvm_config_db#(int unsigned)::set(this, "*", "gen", gen);
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.pipe_agent", "is_active", UVM_PASSIVE);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "ltssm_peer_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", (gen == 4) ? "peer_gen4" : "peer_gen3", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "peer_upstream", rc);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "peer_eq_reqs", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    rivet_gen3_l0_vseq v3;
    rivet_gen4_l0_vseq v4;
    rivet_link_status_vif st;
    int n_ok, n_exp;
    phase.raise_objection(this);
    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", st))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")
    if (gen == 4) begin
      v4 = rivet_gen4_l0_vseq::type_id::create("v4");
      v4.start(env.vsqr);
    end else begin
      v3 = rivet_gen3_l0_vseq::type_id::create("v3");
      v3.start(env.vsqr);
    end
    // Five requests at each block rate
    n_exp = (gen == 4) ? 10 : 5;
    n_ok  = 0;
    void'(uvm_config_db#(int)::get(null, "*", "peer_eq_req_ok", n_ok));
    if (n_ok != n_exp)
      `uvm_error(get_type_name(), $sformatf("%0d of %0d requests answered", n_ok, n_exp))
    for (int l = 0; l < 4; l++)
      if (st.tx_coeff[18*l +: 18] !== eq_preset(8))
        `uvm_error(get_type_name(), $sformatf("lane %0d coefficients %h, preset 8 is %h", l,
                                              st.tx_coeff[18*l +: 18], eq_preset(8)))
    `uvm_info(get_type_name(), $sformatf("%0d requests answered, coefficients %h", n_ok, st.tx_coeff), UVM_LOW)
    st.margin_msg = 8'h15;
    repeat (12) @(posedge st.pclk);
    if (st.txmargin !== 3'd5)
      `uvm_error(get_type_name(), $sformatf("txmargin=%0d, wanted 5", st.txmargin))
    st.margin_msg = 8'h00;
    phase.drop_objection(this);
  endtask
endclass : rivet_eq_req_test

class smoke_eq_req_gen3_x4 extends rivet_eq_req_test;
  `uvm_component_utils(smoke_eq_req_gen3_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    gen = 3;
    rc  = 1'b0;
  endfunction
endclass : smoke_eq_req_gen3_x4

class smoke_eq_req_gen3_rc_x4 extends rivet_eq_req_test;
  `uvm_component_utils(smoke_eq_req_gen3_rc_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    gen = 3;
    rc  = 1'b1;
  endfunction
endclass : smoke_eq_req_gen3_rc_x4

class smoke_eq_req_gen4_x4 extends rivet_eq_req_test;
  `uvm_component_utils(smoke_eq_req_gen4_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    gen = 4;
    rc  = 1'b0;
  endfunction
endclass : smoke_eq_req_gen4_x4

class smoke_eq_req_gen4_rc_x4 extends rivet_eq_req_test;
  `uvm_component_utils(smoke_eq_req_gen4_rc_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    gen = 4;
    rc  = 1'b1;
  endfunction
endclass : smoke_eq_req_gen4_rc_x4

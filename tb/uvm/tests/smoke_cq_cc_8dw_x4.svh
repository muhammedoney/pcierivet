// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen3 and Gen4 x4 Endpoint: the partner reads 8 DW and the user answers with
// one completion. It is longer than one beat of the link layer, so the
// completer's beats have to be packed: a TLP has no gap on the link.

class rivet_cq_cc_8dw_test extends rivet_base_test;
  int unsigned link_w = 4;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    lanes = 4;
    uvm_config_db#(int unsigned)::set(this, "*", "lanes", lanes);
    uvm_config_db#(int unsigned)::set(this, "*", "gen", gen);
    uvm_config_db#(int unsigned)::set(this, "*", "peer_lanes", link_w);
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.pipe_agent", "is_active", UVM_PASSIVE);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "ltssm_peer_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", (gen == 4) ? "peer_gen4" : "peer_gen3", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "dllp_fc_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "tlp_memrd_enable", 1'b1);
    // Parse and acknowledge the DUT's packets at block rates too.
    uvm_config_db#(bit)::set(null, "*", "peer_perf_rc", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_mode", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_require_cc", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    rivet_gen3_l0_vseq    v3;
    rivet_gen4_l0_vseq    v4;
    rivet_tlp_cq_cc_vseq  rd;
    rivet_link_status_vif st;
    bit left_l0;
    int unsigned n_acc, n_dup;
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
    if (st.negotiated_width != link_w[2:0])
      `uvm_error(get_type_name(), $sformatf("Link width %0d, wanted %0d", st.negotiated_width, link_w))
    rd = rivet_tlp_cq_cc_vseq::type_id::create("rd");
    rd.payload_dw = 8;
    // At Gen3 the CC port has the 64-bit layout (docs/pg213-interface.md).
    rd.beat_dw    = (gen == 4) ? 8 : 2;
    fork
      forever begin
        @(posedge st.pclk);
        if ((st.cfg_ltssm_state != 6'h10) && !left_l0) begin
          left_l0 = 1'b1;
          `uvm_error(get_type_name(), $sformatf("Left L0 to 0x%02h", st.cfg_ltssm_state))
        end
      end
    join_none
    rd.start(env.vsqr);
    disable fork;
    void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_stat_rx_accepted", n_acc));
    void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_stat_dut_dup", n_dup));
    if ((n_acc != 1) || (n_dup != 0))
      `uvm_error(get_type_name(), $sformatf("Partner accepted %0d packets and %0d duplicates, 1 and 0 expected",
                                            n_acc, n_dup))
    phase.drop_objection(this);
  endtask
endclass : rivet_cq_cc_8dw_test

class smoke_cq_cc_8dw_gen3_x4 extends rivet_cq_cc_8dw_test;
  `uvm_component_utils(smoke_cq_cc_8dw_gen3_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    gen = 3;
  endfunction
endclass : smoke_cq_cc_8dw_gen3_x4


// The same x4 Endpoint with a partner of 2 Lanes: tokens start on every DW of the
// narrower stream.
class smoke_cq_cc_8dw_gen3_x4_at_x2 extends smoke_cq_cc_8dw_gen3_x4;
  `uvm_component_utils(smoke_cq_cc_8dw_gen3_x4_at_x2)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    link_w = 2;
  endfunction
endclass : smoke_cq_cc_8dw_gen3_x4_at_x2


// The same x4 Endpoint with a partner of 1 Lane: tokens start on every DW of the
// narrower stream.
class smoke_cq_cc_8dw_gen3_x4_at_x1 extends smoke_cq_cc_8dw_gen3_x4;
  `uvm_component_utils(smoke_cq_cc_8dw_gen3_x4_at_x1)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    link_w = 1;
  endfunction
endclass : smoke_cq_cc_8dw_gen3_x4_at_x1

class smoke_cq_cc_8dw_gen4_x4 extends rivet_cq_cc_8dw_test;
  `uvm_component_utils(smoke_cq_cc_8dw_gen4_x4)
  function new(string name, uvm_component parent);
    super.new(name, parent);
    gen = 4;
  endfunction
endclass : smoke_cq_cc_8dw_gen4_x4

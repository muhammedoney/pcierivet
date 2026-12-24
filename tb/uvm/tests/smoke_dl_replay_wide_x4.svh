// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// EP x4 at 8.0 and 16.0 GT/s: TLPs the DUT sends again must reach the partner
// intact. Bursts of writes from 1 to 128 DW go out three times: with the Acks
// withheld until a replay (replay timer), with a Nak, and undisturbed. The
// partner checks the LCRC of every TLP, first sent or replayed. Then the
// partner sends a bad framing token twice; the link must retrain and go on.

class rivet_dl_replay_wide_vseq extends rivet_perf_vseq;
  `uvm_object_utils(rivet_dl_replay_wide_vseq)

  int unsigned n_tlp = 6;
  int unsigned slow = 1;    // a narrow link takes this many times longer
  int unsigned sent;
  bit          seen_rec;

  function new(string name = "rivet_dl_replay_wide_vseq");
    super.new(name);
  endfunction

  function int unsigned stat(string name);
    int unsigned v;
    v = 0;
    void'(uvm_config_db#(int unsigned)::get(null, "*", name, v));
    return v;
  endfunction

  task burst(int unsigned dw, bit a64, string flag);
    rivet_axi_rq_memwr_seq wr;
    int unsigned dup0;
    bit done;
    dup0 = stat("peer_stat_dut_dup");
    if (flag != "") uvm_config_db#(bit)::set(null, "*", flag, 1'b1);
    wr = rivet_axi_rq_memwr_seq::type_id::create($sformatf("wr_dw%0d", dw));
    wr.n_pkt      = n_tlp;
    wr.payload_dw = dw;
    wr.addr_hi    = a64 ? 32'h1 : 32'h0;
    wr.start(p_sequencer.rq_sqr);
    sent += n_tlp;
    done = 1'b0;
    for (int unsigned c = 0; (c < 8_000 * slow) && !done; c++) begin
      @(posedge status_vif.pclk);
      done = (stat("peer_stat_rx_accepted") == sent) &&
             ((flag != "peer_ack_drop_until_dup") || (stat("peer_stat_dut_dup") > dup0));
    end
    // A replay in progress ends, and its Acks return.
    repeat (600 * slow) @(posedge status_vif.pclk);
    if (!done)
      `uvm_fatal(get_type_name(), $sformatf("%0d DW, %s: partner accepted %0d of %0d TLPs, %0d replayed",
                 dw, (flag == "") ? "undisturbed" : flag, stat("peer_stat_rx_accepted"), sent,
                 stat("peer_stat_dut_dup") - dup0))
    if ((flag == "") && (stat("peer_stat_dut_dup") != dup0))
      `uvm_error(get_type_name(), $sformatf("%0d DW: a replay with every TLP acknowledged", dw))
  endtask

  task body();
    int unsigned sizes[$];
    rivet_cfg_mgmt_rw_seq cfg_rw;
    sizes = {1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 16, 17, 31, 32, 33, 64, 127, 128};
    wait_l0();
    start_sidebands(400_000 * slow, 1'b0, 1'b1);
    // Sets Bus Master Enable, without which no request leaves.
    cfg_rw = rivet_cfg_mgmt_rw_seq::type_id::create("cfg_rw");
    cfg_rw.start(p_sequencer.cfg_sqr);
    set_mps(128);
    foreach (sizes[s])
      for (int unsigned a = 0; a < 2; a++) begin
        burst(sizes[s], a[0], "");
        burst(sizes[s], a[0], "peer_ack_drop_until_dup");
        burst(sizes[s], a[0], "peer_nak_go");
      end
    // A framing token with a bit error: Recovery, then L0, and the TLP whose
    // Ack was lost goes again (4.2.2.3.4).
    foreach (sizes[s]) if (sizes[s] inside {4, 32}) begin
      seen_rec = 1'b0;
      fork
        repeat (8_600 * slow) begin
          @(posedge status_vif.pclk);
          if (status_vif.cfg_ltssm_state != 6'h10) seen_rec = 1'b1;
        end
        burst(sizes[s], 1'b0, "peer_sdp_bad_go");
      join
      if (!seen_rec)
        `uvm_error(get_type_name(), "No Recovery after a framing error")
      if (status_vif.cfg_ltssm_state != 6'h10)
        `uvm_error(get_type_name(), $sformatf("Link in state %02h, not L0, after a framing error", status_vif.cfg_ltssm_state))
    end
    burst(8, 1'b0, "");
    if (status_vif.cfg_ltssm_state != 6'h10)
      `uvm_error(get_type_name(), "Link is not in L0 at the end of the test")
    `uvm_info(get_type_name(), $sformatf("%0d TLPs accepted, %0d replayed copies, %0d Naks", sent,
              stat("peer_stat_dut_dup"), stat("peer_stat_nak_tx")), UVM_LOW)
  endtask
endclass : rivet_dl_replay_wide_vseq


class smoke_dl_replay_gen3_x4 extends rivet_base_test;
  `uvm_component_utils(smoke_dl_replay_gen3_x4)

  int unsigned link_w = 4;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    gen = 3;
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
    uvm_config_db#(bit)::set(null, "*", "peer_perf_rc", 1'b1);
    uvm_config_db#(int unsigned)::set(null, "*", "peer_g3_skp_blocks", 20);  // SKP between the packets
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    uvm_sequence_base         l0;
    rivet_dl_replay_wide_vseq rp;
    phase.raise_objection(this);
    if (gen == 4) l0 = rivet_gen4_l0_vseq::type_id::create("gen4_l0");
    else          l0 = rivet_gen3_l0_vseq::type_id::create("gen3_l0");
    rp = rivet_dl_replay_wide_vseq::type_id::create("replay");
    rp.slow = 4 / link_w;
    l0.start(env.vsqr);
    check_link_width(link_w);
    rp.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  function void check_link_width(int unsigned want);
    rivet_link_status_vif st;
    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", st))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")
    if (st.negotiated_width != want[2:0])
      `uvm_error(get_type_name(), $sformatf("Link width %0d, wanted %0d", st.negotiated_width, want))
  endfunction
endclass : smoke_dl_replay_gen3_x4


// The same x4 Endpoint with a partner of 2 Lanes: tokens start on every DW of the
// narrower stream.
class smoke_dl_replay_gen3_x4_at_x2 extends smoke_dl_replay_gen3_x4;
  `uvm_component_utils(smoke_dl_replay_gen3_x4_at_x2)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    link_w = 2;
  endfunction
endclass : smoke_dl_replay_gen3_x4_at_x2


// The same x4 Endpoint with a partner of 1 Lane: tokens start on every DW of the
// narrower stream.
class smoke_dl_replay_gen3_x4_at_x1 extends smoke_dl_replay_gen3_x4;
  `uvm_component_utils(smoke_dl_replay_gen3_x4_at_x1)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    link_w = 1;
  endfunction
endclass : smoke_dl_replay_gen3_x4_at_x1


class smoke_dl_replay_gen4_x4 extends smoke_dl_replay_gen3_x4;
  `uvm_component_utils(smoke_dl_replay_gen4_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
    gen = 4;
  endfunction
endclass : smoke_dl_replay_gen4_x4

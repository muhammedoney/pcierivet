// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Traffic over a physically imperfect link (rivet_pipe_channel knobs set by
// the test). After L0 at Gen2: eight 16 DW MemWr that the link partner must
// accept in order, then eight 16 DW MemRd that it completes with one CplD
// each. Rounds repeat until soak_cycles of traffic have run. A symbol slip on
// the receive side shows up as a DUT NAK (bad LCRC), a framing error, or a
// Recovery entry, which the test checks for.

class rivet_phy_vseq extends uvm_sequence;
  `uvm_object_utils(rivet_phy_vseq)
  `uvm_declare_p_sequencer(rivet_virtual_sequencer)

  int unsigned watchdog_cycles  = 300_000;
  int unsigned fc_settle_cycles = 20_000;
  int unsigned post_cycles      = 2_000;
  int unsigned burst_n          = 8;
  int unsigned burst_dw         = 16;
  int unsigned soak_cycles      = 0;     // keep running rounds this long
  bit          do_rd            = 1;     // 0: MemWr only
  int unsigned wr_wait_cycles   = 60_000;

  // Results the test reads after the sequence ends.
  int unsigned rounds;
  int unsigned recovery_entries;
  int unsigned width_at_l0;
  logic [2:0]  rate_at_l0;
  bit          back_in_l0;

  rivet_link_status_vif status_vif;

  function new(string name = "rivet_phy_vseq");
    super.new(name);
  endfunction

  function int unsigned stat(string name);
    int unsigned v;
    v = 0;
    void'(uvm_config_db#(int unsigned)::get(null, "*", name, v));
    return v;
  endfunction

  // L0 at Gen2: the speed change through Recovery is part of training.
  task wait_l0_gen2(int unsigned max_cyc, output bit ok);
    logic [5:0] prev;
    logic [2:0] prev_rate;
    ok = 1'b0;
    prev = 6'h3F;
    prev_rate = 3'd7;
    for (int unsigned c = 0; c < max_cyc; c++) begin
      @(posedge status_vif.pclk);
      if ((status_vif.cfg_ltssm_state != prev) || (status_vif.pipe_rate != prev_rate))
        `uvm_info(get_type_name(), $sformatf("training: LTSSM 0x%02h rate=%0d width=%0d", status_vif.cfg_ltssm_state,
                  status_vif.pipe_rate, status_vif.negotiated_width), UVM_LOW)
      prev = status_vif.cfg_ltssm_state;
      prev_rate = status_vif.pipe_rate;
      if ((status_vif.cfg_ltssm_state == 6'h10) && status_vif.link_up &&
          (status_vif.pipe_rate == 3'd1)) begin
        ok = 1'b1;
        return;
      end
    end
  endtask

  task wait_stat(string name, int unsigned min_v, int unsigned max_cyc, output bit ok);
    ok = 1'b0;
    for (int unsigned c = 0; c < max_cyc; c++) begin
      @(posedge status_vif.pclk);
      if (stat(name) >= min_v) begin
        ok = 1'b1;
        return;
      end
    end
  endtask

  task body();
    bit ok;
    bit stop_watch;
    int unsigned busy;
    longint unsigned cyc;   // pclk cycles since traffic started
    rivet_axi_st_idle_seq     cq_rdy, rc_rdy, cc_idle;
    rivet_companion_grant_seq comp_grant;
    rivet_cfg_mgmt_rw_seq     cfg_rw;

    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", status_vif))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")

    wait (status_vif.preset_n === 1'b1);
    // First L0 is at Gen1. The partner, as a root port would, then forces
    // Recovery so both sides move to Gen2.
    for (int unsigned c = 0; c < watchdog_cycles; c++) begin
      @(posedge status_vif.pclk);
      if ((status_vif.cfg_ltssm_state == 6'h10) && status_vif.link_up) break;
    end
    if (status_vif.pipe_rate == 3'd0) begin
      repeat (200) @(posedge status_vif.pclk);
      uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
      uvm_config_db#(bit)::set(null, "*", "peer_recovery_go", 1'b1);
      repeat (50) @(posedge status_vif.pclk);
    end
    wait_l0_gen2(watchdog_cycles, ok);
    if (!ok)
      `uvm_fatal(get_type_name(), "Did not reach L0 at Gen2")
    width_at_l0 = status_vif.negotiated_width;
    rate_at_l0  = status_vif.pipe_rate;
    repeat (fc_settle_cycles) @(posedge status_vif.pclk);

    cq_rdy     = rivet_axi_st_idle_seq::type_id::create("cq_rdy");
    rc_rdy     = rivet_axi_st_idle_seq::type_id::create("rc_rdy");
    cc_idle    = rivet_axi_st_idle_seq::type_id::create("cc_idle");
    comp_grant = rivet_companion_grant_seq::type_id::create("comp_grant");
    cfg_rw     = rivet_cfg_mgmt_rw_seq::type_id::create("cfg_rw");
    busy = 400_000 + soak_cycles;
    cq_rdy.cycles     = busy;
    rc_rdy.cycles     = busy;
    cc_idle.cycles    = busy;
    comp_grant.cycles = busy;

    rounds           = 0;
    recovery_entries = 0;
    back_in_l0       = 1'b0;
    stop_watch       = 1'b0;
    cyc              = 0;

    fork
      cq_rdy.start(p_sequencer.cq_sqr);
      rc_rdy.start(p_sequencer.rc_sqr);
      cc_idle.start(p_sequencer.cc_sqr);
      comp_grant.start(p_sequencer.comp_sqr);
      begin
        logic [5:0] prev;
        prev = status_vif.cfg_ltssm_state;
        while (!stop_watch) begin
          @(posedge status_vif.pclk);
          cyc++;
          if (status_vif.cfg_ltssm_state != prev)
            `uvm_info(get_type_name(), $sformatf("LTSSM 0x%02h -> 0x%02h", prev,
                      status_vif.cfg_ltssm_state), UVM_LOW)
          if ((status_vif.cfg_ltssm_state == 6'h0B) && (prev != 6'h0B))
            recovery_entries++;
          prev = status_vif.cfg_ltssm_state;
        end
      end
      begin
        cfg_rw.start(p_sequencer.cfg_sqr);
        do begin
          rivet_axi_rq_memwr_seq   rq_wr;
          rivet_axi_rq_memrd32_seq rq_rd;
          int unsigned wr_base, cpl_base;

          wr_base = stat("peer_stat_rx_accepted");
          rq_wr = rivet_axi_rq_memwr_seq::type_id::create("rq_wr");
          rq_wr.addr       = 32'h0000_2000;
          rq_wr.payload_dw = burst_dw;
          rq_wr.n_pkt      = burst_n;
          rq_wr.tag        = 8'h40;
          rq_wr.start(p_sequencer.rq_sqr);
          wait_stat("peer_stat_rx_accepted", wr_base + burst_n, wr_wait_cycles, ok);
          if (!ok)
            `uvm_fatal(get_type_name(), $sformatf("Round %0d: peer accepted %0d of %0d MemWr",
                       rounds, stat("peer_stat_rx_accepted") - wr_base, burst_n))

          if (do_rd) begin
          // Completions only for the reads: the partner answers every DUT
          // TLP while peer_cpld_auto is set.
          cpl_base = stat("peer_stat_cpld_auto");
          uvm_config_db#(int unsigned)::set(null, "*", "peer_cpld_dw", burst_dw);
          uvm_config_db#(bit)::set(null, "*", "peer_cpld_auto", 1'b1);
          rq_rd = rivet_axi_rq_memrd32_seq::type_id::create("rq_rd");
          rq_rd.addr         = 32'h0000_1000;
          rq_rd.payload_dw   = burst_dw;
          rq_rd.n_pkt        = burst_n;
          rq_rd.tag          = 8'h60;
          rq_rd.requester_id = 16'h0100;
          rq_rd.start(p_sequencer.rq_sqr);
          wait_stat("peer_stat_cpld_auto", cpl_base + burst_n, 60_000, ok);
          uvm_config_db#(bit)::set(null, "*", "peer_cpld_auto", 1'b0);
          if (!ok)
            `uvm_fatal(get_type_name(), $sformatf("Round %0d: peer sent %0d of %0d CplD",
                       rounds, stat("peer_stat_cpld_auto") - cpl_base, burst_n))
          end
          repeat (post_cycles) @(posedge status_vif.pclk);
          rounds++;
        end while (cyc < soak_cycles);
        wait_l0_gen2(watchdog_cycles, back_in_l0);
        stop_watch = 1'b1;
      end
    join_any
    disable fork;

    `uvm_info(get_type_name(),
      $sformatf("done: rounds=%0d recovery=%0d width=%0d rate=%0d skp_sent=%0d eb_added=%0d eb_removed=%0d inv_syms=%0d",
                rounds, recovery_entries, width_at_l0, rate_at_l0, stat("peer_stat_skp_sent"),
                stat("chan_eb_added"), stat("chan_eb_removed"), stat("chan_inv_syms")), UVM_LOW)
  endtask
endclass : rivet_phy_vseq

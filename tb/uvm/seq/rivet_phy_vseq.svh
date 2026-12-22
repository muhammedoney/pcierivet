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
  bit          rdy_rand         = 0;     // random CQ and RC tready
  int unsigned cq_n             = 0;     // partner MemRd into BAR0, answered on CC
  bit          cq_every_round   = 0;     // partner reads in every round, not only the first
  // Before traffic the partner assigns the endpoint this {bus, devfn} with a
  // Type 0 CfgWr to function 0 (the others get UR), so every TLP the DUT
  // sends afterwards carries own_id_exp.
  bit [15:0]   cfg_bdf          = 16'h5A28;
  bit [15:0]   own_id_exp       = 16'h5A28;
  bit          rand_sizes       = 0;     // per round: 1-8 TLPs, MemWr 1-256 DW, MemRd 1-128 DW
  int unsigned msi_period       = 0;     // user-clock cycles between MSIs; 0 = none
  int unsigned cq_done;                  // CQ reads answered
  // Running totals the test checks against.
  int unsigned wr_total, rd_total, rd_bytes_total, msi_sent_n, msi_fail_n;
  bit [7:0]    exp_rc_tags[$];
  virtual rivet_interrupt_if intr_vif;
  bit          traffic_done, msi_go, msi_busy;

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

  // From reset to L0 at Gen2 with credits settled, then the partner's
  // Type 0 CfgWr that assigns the endpoint its bus and device.
  virtual task bring_up();
    bit ok;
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
    uvm_config_db#(bit [15:0])::set(null, "*", "peer_cfgwr_bdf", cfg_bdf);
    uvm_config_db#(bit)::set(null, "*", "peer_cfgwr_go", 1'b1);
    for (int unsigned c = 0; c < 20_000; c++) begin
      bit go;
      @(posedge status_vif.pclk);
      go = 1'b1;
      void'(uvm_config_db#(bit)::get(null, "*", "peer_cfgwr_go", go));
      if (!go) break;
    end
    // Time for the DUT to take the write and return its Cpl.
    repeat (2000) @(posedge status_vif.pclk);
  endtask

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

  // cq_n partner MemRd into BAR0, one at a time: each must reach CQ once
  // before the bench answers it on CC. Tags 0x80 and up.
  task cq_reads();
    for (int unsigned i = 0; i < cq_n; i++) begin
      rivet_axi_cc_cpld_seq cc;
      bit done;
      int unsigned cq_before;
      uvm_config_db#(bit)::set(null, "*", "peer_memrd_go", 1'b0);
      uvm_config_db#(bit [7:0])::set(null, "*", "peer_memrd_tag", 8'h80 + 8'(cq_done % 64));
      done = 1'b1;
      for (int unsigned c = 0; c < 4_000 && done; c++) begin
        @(posedge status_vif.pclk);
        done = 1'b0;   // never set before the first read
        void'(uvm_config_db#(bit)::get(null, "*", "peer_tlp_memrd_done", done));
      end
      if (done)
        `uvm_fatal(get_type_name(), $sformatf("Partner MemRd %0d did not rearm", i))
      cq_before = stat("sb_cq_pkts");
      uvm_config_db#(bit)::set(null, "*", "peer_memrd_go", 1'b1);
      wait_stat("sb_cq_pkts", cq_before + 1, 80_000, done);
      if (!done)
        `uvm_fatal(get_type_name(), $sformatf("Partner MemRd %0d did not reach CQ", i))
      cc = rivet_axi_cc_cpld_seq::type_id::create($sformatf("cc_%0d", i));
      cc.tag          = 8'h80 + 8'(cq_done % 64);
      cc.requester_id = 16'h0100;
      cc.completer_id = 16'h0100;
      cc.data         = 32'hC0DE_0000 + cq_done;
      cc.lower_addr   = 7'h10;
      cc.start(p_sequencer.cc_sqr);
      cq_done++;
    end
    uvm_config_db#(bit)::set(null, "*", "peer_memrd_go", 1'b0);
  endtask

  // An MSI (vector 0) every msi_period user clocks until traffic ends. Each
  // waits for msi_sent or msi_fail before the next.
  task msi_loop();
    wait (msi_go || traffic_done);
    while (!traffic_done) begin
      bit sent;
      for (int unsigned c = 0; c < msi_period; c++) begin
        @(posedge intr_vif.aclk);
        if (traffic_done) return;
      end
      msi_busy = 1'b1;
      intr_vif.msi_int = 32'h1;
      repeat (8) @(posedge intr_vif.aclk);
      intr_vif.msi_int = '0;
      sent = 1'b0;
      for (int unsigned c = 0; c < 20_000; c++) begin
        @(posedge intr_vif.aclk);
        if (intr_vif.msi_sent) begin sent = 1'b1; break; end
        if (intr_vif.msi_fail) break;
      end
      if (sent) msi_sent_n++; else msi_fail_n++;
      msi_busy = 1'b0;
    end
  endtask

  task body();
    bit ok;
    bit stop_watch;
    int unsigned busy;
    longint unsigned cyc;   // pclk cycles since traffic started
    rivet_axi_st_idle_seq     cq_idle, rc_idle, cc_idle;
    rivet_axi_st_ready_rand_seq cq_rnd, rc_rnd;
    rivet_companion_grant_seq comp_grant;
    rivet_cfg_mgmt_rw_seq     cfg_rw;
    rivet_cfg_mgmt_msi_prog_seq cfg_msi;

    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", status_vif))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")

    bring_up();

    cq_idle    = rivet_axi_st_idle_seq::type_id::create("cq_idle");
    rc_idle    = rivet_axi_st_idle_seq::type_id::create("rc_idle");
    cq_rnd     = rivet_axi_st_ready_rand_seq::type_id::create("cq_rnd");
    rc_rnd     = rivet_axi_st_ready_rand_seq::type_id::create("rc_rnd");
    cc_idle    = rivet_axi_st_idle_seq::type_id::create("cc_idle");
    comp_grant = rivet_companion_grant_seq::type_id::create("comp_grant");
    cfg_rw     = rivet_cfg_mgmt_rw_seq::type_id::create("cfg_rw");
    busy = 400_000 + soak_cycles;
    cq_idle.cycles    = busy;
    rc_idle.cycles    = busy;
    cq_rnd.cycles     = busy;
    rc_rnd.cycles     = busy;
    cq_done           = 0;
    cc_idle.cycles    = busy;
    comp_grant.cycles = busy;

    rounds           = 0;
    recovery_entries = 0;
    back_in_l0       = 1'b0;
    stop_watch       = 1'b0;
    traffic_done     = 1'b0;
    msi_go           = 1'b0;
    msi_busy         = 1'b0;
    if (msi_period != 0)
      if (!uvm_config_db#(virtual rivet_interrupt_if)::get(null, "uvm_test_top", "intr_vif", intr_vif))
        `uvm_fatal(get_type_name(), "intr_vif not set")
    cyc              = 0;

    fork
      if (rdy_rand) cq_rnd.start(p_sequencer.cq_sqr); else cq_idle.start(p_sequencer.cq_sqr);
      if (rdy_rand) rc_rnd.start(p_sequencer.rc_sqr); else rc_idle.start(p_sequencer.rc_sqr);
      // CC carries completions for partner reads when cq_n is set.
      if (cq_n == 0) cc_idle.start(p_sequencer.cc_sqr); else wait (stop_watch);
      comp_grant.start(p_sequencer.comp_sqr);
      begin
        if (msi_period != 0) msi_loop();
        wait (stop_watch);
      end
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
        if (msi_period != 0) begin
          cfg_msi = rivet_cfg_mgmt_msi_prog_seq::type_id::create("cfg_msi");
          cfg_msi.start(p_sequencer.cfg_sqr);
          msi_go = 1'b1;
        end
        do begin
          rivet_axi_rq_memwr_seq   rq_wr;
          rivet_axi_rq_memrd32_seq rq_rd;
          int unsigned wr_base, cpl_base;
          int unsigned bn, wdw, rdw;

          bn  = rand_sizes ? $urandom_range(8, 1)   : burst_n;
          wdw = rand_sizes ? $urandom_range(256, 1) : burst_dw;
          rdw = rand_sizes ? $urandom_range(128, 1) : burst_dw;
          // With cq_every_round the partner's reads run alongside the DUT's
          // own traffic, so both directions share the link.
          fork
          if (cq_every_round) cq_reads();
          begin
          wr_base = stat("peer_stat_rx_accepted");
          rq_wr = rivet_axi_rq_memwr_seq::type_id::create("rq_wr");
          rq_wr.addr       = 32'h0000_2000;
          rq_wr.payload_dw = wdw;
          rq_wr.n_pkt      = bn;
          rq_wr.tag        = 8'h40;
          rq_wr.start(p_sequencer.rq_sqr);
          wait_stat("peer_stat_rx_accepted", wr_base + bn, wr_wait_cycles, ok);
          if (!ok)
            `uvm_fatal(get_type_name(), $sformatf("Round %0d: peer accepted %0d of %0d MemWr",
                       rounds, stat("peer_stat_rx_accepted") - wr_base, bn))
          wr_total += bn;

          if (do_rd) begin
          // Completions only for the reads: the partner answers every DUT
          // TLP while peer_cpld_auto is set.
          cpl_base = stat("peer_stat_cpld_auto");
          uvm_config_db#(int unsigned)::set(null, "*", "peer_cpld_dw", rdw);
          uvm_config_db#(bit)::set(null, "*", "peer_cpld_auto", 1'b1);
          rq_rd = rivet_axi_rq_memrd32_seq::type_id::create("rq_rd");
          rq_rd.addr         = 32'h0000_1000;
          rq_rd.payload_dw   = rdw;
          rq_rd.n_pkt        = bn;
          for (int unsigned j = 0; j < bn; j++) exp_rc_tags.push_back(8'h60 + 8'(j));
          rq_rd.tag          = 8'h60;
          rq_rd.requester_id = 16'h0100;
          rq_rd.start(p_sequencer.rq_sqr);
          wait_stat("peer_stat_cpld_auto", cpl_base + bn, 60_000, ok);
          uvm_config_db#(bit)::set(null, "*", "peer_cpld_auto", 1'b0);
          if (!ok)
            `uvm_fatal(get_type_name(), $sformatf("Round %0d: peer sent %0d of %0d CplD",
                       rounds, stat("peer_stat_cpld_auto") - cpl_base, bn))
          rd_total       += bn;
          rd_bytes_total += bn * rdw * 4;
          end
          end
          join
          if ((rounds == 0) && !cq_every_round) cq_reads();
          repeat (post_cycles) @(posedge status_vif.pclk);
          rounds++;
        end while (cyc < soak_cycles);
        traffic_done = 1'b1;
        wait (!msi_busy);
        repeat (post_cycles) @(posedge status_vif.pclk);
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

// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Link disruption during traffic, Gen2 x4: PERST# in the middle of an RQ
// MemWr, Recovery, Hot Reset, or Link Disable during a MemWr burst. The
// vseq drives the traffic and the disruption; the test checks the TLPs the
// partner received.

class rivet_disrupt_vseq extends rivet_phy_vseq;
  `uvm_object_utils(rivet_disrupt_vseq)

  typedef enum {DISRUPT_PERST, DISRUPT_RECOVERY, DISRUPT_HOT_RESET, DISRUPT_DISABLE} disrupt_e;
  disrupt_e    kind         = DISRUPT_RECOVERY;
  int unsigned perst_cycles = 500;   // 2 us at the 250 MHz pclk
  int unsigned burst_pkts   = 8;
  int unsigned burst_dws    = 128;  // 8 x 512 B: about 600 pclk of traffic at Gen2 x4

  // Results for the test's checks.
  bit          disrupted;   // the disruption happened (state seen or PERST# driven)
  bit [31:0]   id_after;    // cfg_mgmt DW0 after the disruption
  bit [31:0]   cmd_after;   // Command after the disruption, before it is set again
  bit          after_ok;    // the MemWr sent after L0 reached the partner
  int unsigned n_rx_at_reset;  // TLPs the partner held when Hot Reset or Disabled was entered

  rivet_axi_st_vif rq_vif;
  rivet_pipe_ltssm_peer peer;

  function new(string name = "rivet_disrupt_vseq");
    super.new(name);
  endfunction

  task cfg_access(bit wr, bit [9:0] a, bit [31:0] d, output bit [31:0] rd);
    rivet_cfg_mgmt_one_seq s;
    s = rivet_cfg_mgmt_one_seq::type_id::create("cfg_one");
    s.wr = wr; s.a = a; s.d = d;
    s.start(p_sequencer.cfg_sqr);
    rd = s.rd;
  endtask

  // n MemWr of dw DW each, tags tag, tag+1, ... Payload DW d is 0xA500_0000 + d.
  task send_wr(int unsigned n, int unsigned dw, bit [7:0] tag);
    rivet_axi_rq_memwr_seq wr;
    wr = rivet_axi_rq_memwr_seq::type_id::create("wr");
    wr.addr       = 32'h0000_2000;
    wr.payload_dw = dw;
    wr.n_pkt      = n;
    wr.tag        = tag;
    wr.start(p_sequencer.rq_sqr);
  endtask

  // Wait for the LTSSM to reach state s (Hot Reset 0x27, Disabled 0x20, Recovery 0x0B).
  task wait_state(logic [5:0] s, int unsigned max_cyc, output bit seen);
    seen = 1'b0;
    for (int unsigned c = 0; c < max_cyc; c++) begin
      @(posedge status_vif.pclk);
      if (status_vif.cfg_ltssm_state == s) begin
        seen = 1'b1;
        return;
      end
    end
  endtask

  // After the link is back: read DW0 and Command, set MSE and BME as a host
  // re-enumerating would, and send one 16-DW MemWr (tag 0x50).
  task after_l0();
    bit [31:0] rd;
    int unsigned base;
    cfg_access(1'b0, 10'h000, 32'h0, id_after);
    cfg_access(1'b0, 10'h001, 32'h0, cmd_after);
    cfg_access(1'b1, 10'h001, 32'h0000_0006, rd);
    base = stat("peer_stat_rx_accepted");
    send_wr(1, 16, 8'h50);
    wait_stat("peer_stat_rx_accepted", base + 1, 200_000, after_ok);
  endtask

  task disrupt();
    bit ok, seen;
    bit [31:0] rd;
    int unsigned base;
    cfg_access(1'b1, 10'h001, 32'h0000_0006, rd);   // MSE + BME
    base = stat("peer_stat_rx_accepted");
    unique case (kind)
      DISRUPT_PERST: begin
        fork
          send_wr(1, 64, 8'h40);
          begin
            int unsigned beats;
            beats = 0;
            // Assert PERST# once the RQ has taken eight beats of the packet.
            while (beats < 8) begin
              @(posedge rq_vif.aclk);
              if (rq_vif.tvalid && rq_vif.tready[0]) beats++;
            end
            status_vif.perst_assert = 1'b1;
            disrupted = 1'b1;
            repeat (perst_cycles) @(posedge status_vif.pclk);
            status_vif.perst_assert = 1'b0;
          end
        join
        bring_up();
        after_l0();
      end
      DISRUPT_RECOVERY: begin
        fork
          send_wr(burst_pkts, burst_dws, 8'h40);
          begin
            // Once the partner has the first TLP, the rest are in flight.
            wait_stat("peer_stat_rx_accepted", base + 1, 20_000, ok);
            // A retrain at the current rate, not a speed change.
            uvm_config_db#(bit)::set(null, "*", "peer_recovery_plain", 1'b1);
            uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
            uvm_config_db#(bit)::set(null, "*", "peer_recovery_go", 1'b1);
            wait_state(6'h0B, 20_000, seen);
            disrupted = seen;
          end
        join
        wait_stat("peer_stat_rx_accepted", base + burst_pkts, 400_000, ok);
        if (!ok)
          `uvm_error(get_type_name(), $sformatf("Partner accepted %0d of %0d MemWr across Recovery",
                     stat("peer_stat_rx_accepted") - base, burst_pkts))
        // Long enough for a late duplicate to show up.
        repeat (5000) @(posedge status_vif.pclk);
        wait_l0_gen2(watchdog_cycles, ok);
        if (!ok)
          `uvm_error(get_type_name(), "Not in L0 at Gen2 after Recovery")
      end
      DISRUPT_HOT_RESET, DISRUPT_DISABLE: begin
        fork
          send_wr(burst_pkts, burst_dws, 8'h40);
          begin
            // Once the partner has the first TLP, the rest are in flight.
            wait_stat("peer_stat_rx_accepted", base + 1, 20_000, ok);
            uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
            uvm_config_db#(bit)::set(null, "*", (kind == DISRUPT_DISABLE) ? "peer_disable_go" : "peer_hot_reset_go", 1'b1);
            wait_state((kind == DISRUPT_DISABLE) ? 6'h20 : 6'h27, 20_000, seen);
            disrupted = seen;
            n_rx_at_reset = peer.rx_tlps.size();
          end
        join
        if (!disrupted)
          `uvm_fatal(get_type_name(), "Did not enter Hot Reset (0x27) or Disabled (0x20)")
        bring_up();
        after_l0();
      end
    endcase
  endtask

  task body();
    rivet_axi_st_idle_seq     cq_idle, rc_idle, cc_idle;
    rivet_companion_grant_seq comp_grant;

    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", status_vif))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")
    if (!uvm_config_db#(rivet_axi_st_vif)::get(null, "uvm_test_top.env.rq_agent", "vif", rq_vif))
      `uvm_fatal(get_type_name(), "RQ vif not set")
    if (!$cast(peer, uvm_top.find("uvm_test_top.env.ltssm_peer")))
      `uvm_fatal(get_type_name(), "ltssm_peer not found")

    bring_up();

    cq_idle    = rivet_axi_st_idle_seq::type_id::create("cq_idle");
    rc_idle    = rivet_axi_st_idle_seq::type_id::create("rc_idle");
    cc_idle    = rivet_axi_st_idle_seq::type_id::create("cc_idle");
    comp_grant = rivet_companion_grant_seq::type_id::create("comp_grant");
    cq_idle.cycles    = 4_000_000;
    rc_idle.cycles    = 4_000_000;
    cc_idle.cycles    = 4_000_000;
    comp_grant.cycles = 4_000_000;

    fork
      cq_idle.start(p_sequencer.cq_sqr);
      rc_idle.start(p_sequencer.rc_sqr);
      cc_idle.start(p_sequencer.cc_sqr);
      comp_grant.start(p_sequencer.comp_sqr);
      begin
        logic [5:0] prev;
        prev = status_vif.cfg_ltssm_state;
        forever begin
          @(posedge status_vif.pclk);
          if (status_vif.cfg_ltssm_state != prev)
            `uvm_info(get_type_name(), $sformatf("LTSSM 0x%02h -> 0x%02h link_up=%0b accepted=%0d",
                      prev, status_vif.cfg_ltssm_state, status_vif.link_up, stat("peer_stat_rx_accepted")), UVM_LOW)
          prev = status_vif.cfg_ltssm_state;
        end
      end
      disrupt();
    join_any
    disable fork;
  endtask
endclass : rivet_disrupt_vseq

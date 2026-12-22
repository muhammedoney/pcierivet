// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Data link fault scenarios. The link partner injects one fault after L0 and
// the test checks that the transaction still completes exactly once.
//
//   F_LCRC        peer CplD with a bad LCRC: DUT NAKs, peer resends, one RC
//   F_SEQ_DUP     peer MemRd sent twice with the same sequence number: one CQ
//   F_NAK_RX      peer NAKs a DUT MemWr: DUT replays it
//   F_ACK_LOST    peer withholds ACKs: DUT replays on its replay timer
//   F_REPLAY_ROLL peer withholds every ACK: REPLAY_NUM rolls over, the DUT
//                 retrains through Recovery, and the burst still completes
//   F_END_PAD     peer CplD ends in PAD, not END (a framing error): the DUT
//                 discards it and NAKs, peer resends, one RC (4.2.2.3.3)
//   F_NULLIFY     peer CplD nullified (EDB, LCRC inverted), then its good copy:
//                 no Nak, no error, one RC (3.6.3.1)

class rivet_dl_fault_vseq extends uvm_sequence;
  `uvm_object_utils(rivet_dl_fault_vseq)
  `uvm_declare_p_sequencer(rivet_virtual_sequencer)

  typedef enum {F_LCRC, F_SEQ_DUP, F_NAK_RX, F_ACK_LOST, F_REPLAY_ROLL, F_END_PAD, F_NULLIFY} fault_e;

  fault_e      fault            = F_LCRC;
  int unsigned watchdog_cycles  = 200_000;
  int unsigned fc_settle_cycles = 40_000;
  int unsigned post_cycles      = 4_000;
  int unsigned burst_n          = 8;   // more than 16 fills the DUT's retry buffer
  int unsigned burst_dw         = 16;
  int unsigned ack_drop         = 2;
  int unsigned roll_n           = 1;   // F_REPLAY_ROLL: retrains to withhold ACKs through
  bit          expect_replay    = 1;   // F_NAK_RX: 0 when the Nak leaves nothing to replay
  // 1: enable every error Message in Device Control first (6.2.5). Then a
  // Correctable fault must bring an ERR_COR; with 0 no error Message may come.
  bit          err_msg_en       = 0;

  // Results the test reads after the sequence ends.
  int unsigned recovery_entries;
  bit          back_in_l0;

  rivet_link_status_vif status_vif;

  function new(string name = "rivet_dl_fault_vseq");
    super.new(name);
  endfunction

  function int unsigned peer_stat(string name);
    int unsigned v;
    v = 0;
    void'(uvm_config_db#(int unsigned)::get(null, "*", name, v));
    return v;
  endfunction

  task wait_l0(int unsigned max_cyc, output bit ok);
    ok = 1'b0;
    for (int unsigned c = 0; c < max_cyc; c++) begin
      @(posedge status_vif.pclk);
      if ((status_vif.cfg_ltssm_state == 6'h10) && status_vif.link_up) begin
        ok = 1'b1;
        return;
      end
    end
  endtask

  // Wait until a peer statistic reaches at least min_v.
  task wait_stat(string name, int unsigned min_v, int unsigned max_cyc, output bit ok);
    ok = 1'b0;
    for (int unsigned c = 0; c < max_cyc; c++) begin
      @(posedge status_vif.pclk);
      if (peer_stat(name) >= min_v) begin
        ok = 1'b1;
        return;
      end
    end
  endtask

  task wait_flag(string name, int unsigned max_cyc, output bit ok);
    bit v;
    ok = 1'b0;
    for (int unsigned c = 0; c < max_cyc; c++) begin
      @(posedge status_vif.pclk);
      v = 1'b0;
      void'(uvm_config_db#(bit)::get(null, "*", name, v));
      if (v) begin
        ok = 1'b1;
        return;
      end
    end
  endtask

  task body();
    bit ok;
    bit stop_watch;
    int unsigned busy;
    rivet_axi_st_idle_seq     cq_rdy, rc_rdy, cc_idle, rq_idle;
    rivet_companion_grant_seq comp_grant;
    rivet_cfg_mgmt_rw_seq     cfg_rw;
    rivet_axi_rq_memrd32_seq  rq_rd;
    rivet_axi_rq_memwr_seq    rq_wr;
    rivet_axi_cc_cpld_seq     cc_cpl;

    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", status_vif))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")

    wait (status_vif.preset_n === 1'b1);
    wait_l0(watchdog_cycles, ok);
    if (!ok)
      `uvm_fatal(get_type_name(), "Did not reach L0")
    repeat (fc_settle_cycles) @(posedge status_vif.pclk);

    cq_rdy     = rivet_axi_st_idle_seq::type_id::create("cq_rdy");
    rc_rdy     = rivet_axi_st_idle_seq::type_id::create("rc_rdy");
    comp_grant = rivet_companion_grant_seq::type_id::create("comp_grant");
    cfg_rw     = rivet_cfg_mgmt_rw_seq::type_id::create("cfg_rw");

    busy = 200_000;
    cq_rdy.cycles     = busy;
    rc_rdy.cycles     = busy;
    comp_grant.cycles = busy;

    recovery_entries = 0;
    back_in_l0       = 1'b0;
    stop_watch       = 1'b0;

    fork
      cq_rdy.start(p_sequencer.cq_sqr);
      rc_rdy.start(p_sequencer.rc_sqr);
      comp_grant.start(p_sequencer.comp_sqr);
      // Count entries into Recovery.RcvrLock after the first L0.
      begin
        logic [5:0] prev;
        prev = status_vif.cfg_ltssm_state;
        while (!stop_watch) begin
          @(posedge status_vif.pclk);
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
        if (err_msg_en) begin
          rivet_cfg_mgmt_one_seq dc;
          dc = rivet_cfg_mgmt_one_seq::type_id::create("dev_ctl_rd");
          dc.wr = 1'b0;
          dc.a  = 10'd30;
          dc.start(p_sequencer.cfg_sqr);
          // Status bits are RW1C: write them 0. Report enables in bits 3:0.
          dc.d  = {16'h0, dc.rd[15:4], 4'hF};
          dc.wr = 1'b1;
          dc.start(p_sequencer.cfg_sqr);
        end
        case (fault)
          F_LCRC, F_END_PAD, F_NULLIFY: begin
            cc_idle = rivet_axi_st_idle_seq::type_id::create("cc_idle");
            cc_idle.cycles = busy;
            fork cc_idle.start(p_sequencer.cc_sqr); join_none
            rq_rd = rivet_axi_rq_memrd32_seq::type_id::create("rq_rd");
            rq_rd.addr = 32'h0000_1000;
            rq_rd.tag  = 8'h11;
            rq_rd.requester_id = 16'h0100;
            rq_rd.start(p_sequencer.rq_sqr);
            repeat (200) @(posedge status_vif.pclk);
            uvm_config_db#(bit)::set(null, "*", (fault == F_END_PAD) ? "peer_end_pad_go" : (fault == F_NULLIFY) ? "peer_nullify_go" : "peer_lcrc_bad_go", 1'b1);
            uvm_config_db#(bit)::set(null, "*", "peer_cpld_go", 1'b1);
            wait_flag("peer_tlp_cpld_done", 80_000, ok);
            if (!ok) `uvm_fatal(get_type_name(), "Peer did not send the CplD")
            wait_stat("peer_stat_resent", 1, 40_000, ok);
            if (!ok) `uvm_error(get_type_name(), "Peer never resent the CplD (no NAK from the DUT?)")
          end
          F_SEQ_DUP: begin
            rq_idle = rivet_axi_st_idle_seq::type_id::create("rq_idle");
            rq_idle.cycles = busy;
            fork rq_idle.start(p_sequencer.rq_sqr); join_none
            uvm_config_db#(bit)::set(null, "*", "peer_memrd_go", 1'b1);
            wait_flag("peer_tlp_memrd_done", 80_000, ok);
            if (!ok) `uvm_fatal(get_type_name(), "Peer did not send the MemRd")
            uvm_config_db#(bit)::set(null, "*", "peer_seq_dup_go", 1'b1);
            wait_stat("peer_stat_seq_dup", 1, 40_000, ok);
            if (!ok) `uvm_fatal(get_type_name(), "Peer did not send the duplicate")
            repeat (2000) @(posedge status_vif.pclk);
            // The next TLP after the duplicate must arrive alone: the dropped
            // duplicate must leave nothing behind for the TL.
            uvm_config_db#(bit)::set(null, "*", "peer_memrd_rearm", 1'b1);
            repeat (200) @(posedge status_vif.pclk);
            uvm_config_db#(bit [7:0])::set(null, "*", "peer_memrd_tag", 8'h24);
            uvm_config_db#(bit)::set(null, "*", "peer_memrd_go", 1'b1);
            wait_flag("peer_tlp_memrd_done", 80_000, ok);
            if (!ok) `uvm_fatal(get_type_name(), "Peer did not send the MemRd after the duplicate")
            repeat (2000) @(posedge status_vif.pclk);
            cc_cpl = rivet_axi_cc_cpld_seq::type_id::create("cc_cpl");
            cc_cpl.tag          = 8'h23;
            cc_cpl.requester_id = 16'h0100;
            cc_cpl.completer_id = 16'h0100;
            cc_cpl.data         = 32'hA5A5_5A5A;
            cc_cpl.lower_addr   = 7'h10;
            cc_cpl.start(p_sequencer.cc_sqr);
            cc_cpl = rivet_axi_cc_cpld_seq::type_id::create("cc_cpl2");
            cc_cpl.tag          = 8'h24;
            cc_cpl.requester_id = 16'h0100;
            cc_cpl.completer_id = 16'h0100;
            cc_cpl.data         = 32'h5A5A_A5A5;
            cc_cpl.lower_addr   = 7'h10;
            cc_cpl.start(p_sequencer.cc_sqr);
            uvm_config_db#(bit [7:0])::set(null, "*", "peer_memrd_tag", 8'h23);
          end
          F_NAK_RX, F_ACK_LOST, F_REPLAY_ROLL: begin
            int unsigned n;
            cc_idle = rivet_axi_st_idle_seq::type_id::create("cc_idle");
            cc_idle.cycles = busy;
            fork cc_idle.start(p_sequencer.cc_sqr); join_none
            n = (fault == F_NAK_RX) ? 1 : burst_n;
            if (fault == F_NAK_RX)
              uvm_config_db#(bit)::set(null, "*", "peer_nak_go", 1'b1);
            else if (fault == F_ACK_LOST)
              uvm_config_db#(bit)::set(null, "*", "peer_ack_drop_until_dup", 1'b1);
            else
              uvm_config_db#(int unsigned)::set(null, "*", "peer_ack_drop_n", 32'hFFFF_FFFF);
            rq_wr = rivet_axi_rq_memwr_seq::type_id::create("rq_wr");
            rq_wr.addr       = 32'h0000_2000;
            rq_wr.payload_dw = burst_dw;
            rq_wr.n_pkt      = n;
            rq_wr.tag        = 8'h40;
            rq_wr.start(p_sequencer.rq_sqr);
            if (fault == F_REPLAY_ROLL) begin
              // Withhold every ACK until REPLAY_NUM has rolled over and the DUT
              // has retrained roll_n times, then let ACKs through again.
              for (int unsigned c = 0; (c < 200_000) && (recovery_entries < roll_n); c++)
                @(posedge status_vif.pclk);
              uvm_config_db#(int unsigned)::set(null, "*", "peer_ack_drop_n", 0);
              if (recovery_entries < roll_n)
                `uvm_error(get_type_name(), $sformatf("%0d Recovery entries after withholding every ACK, expected %0d", recovery_entries, roll_n))
            end
            // Every TLP must be accepted by the peer, in order, with the
            // replays the fault forces.
            wait_stat("peer_stat_rx_accepted", n, 150_000, ok);
            if (!ok)
              `uvm_error(get_type_name(),
                $sformatf("Peer accepted %0d of %0d DUT TLPs",
                          peer_stat("peer_stat_rx_accepted"), n))
            if (expect_replay) begin
              wait_stat("peer_stat_dut_dup", 1, 20_000, ok);
              if (!ok) `uvm_error(get_type_name(), "DUT never replayed a TLP")
            end
          end
        endcase
        repeat (post_cycles) @(posedge status_vif.pclk);
        wait_l0(watchdog_cycles, back_in_l0);
        stop_watch = 1'b1;
      end
    join_any
    disable fork;

    // Device Status: Bad TLP, a Replay Timer timeout and REPLAY_NUM rollover
    // are Correctable errors (6.2.7); none of these faults is uncorrectable.
    begin
      rivet_cfg_mgmt_one_seq one;
      one = rivet_cfg_mgmt_one_seq::type_id::create("dev_sts");
      one.wr = 1'b0;
      one.a  = 10'd30;
      one.start(p_sequencer.cfg_sqr);
      `uvm_info(get_type_name(), $sformatf("Device Status 0x%04h", one.rd[31:16]), UVM_LOW)
      if (((fault == F_LCRC) || (fault == F_END_PAD) || (fault == F_ACK_LOST) || (fault == F_REPLAY_ROLL)) && !one.rd[16])
        `uvm_error(get_type_name(), $sformatf("Device Status 0x%04h after %s: Correctable Error Detected not set", one.rd[31:16], fault.name()))
      if ((fault == F_NULLIFY) && one.rd[16])
        `uvm_error(get_type_name(), $sformatf("Device Status 0x%04h after %s: a nullified TLP is no error, Correctable Error Detected set", one.rd[31:16], fault.name()))
      begin
        int unsigned n_cor, n_nf, n_fatal;
        bit          cor_fault;
        n_cor = 0; n_nf = 0; n_fatal = 0;
        repeat (2000) @(posedge status_vif.pclk);
        void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_stat_err_cor", n_cor));
        void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_stat_err_nf", n_nf));
        void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_stat_err_fatal", n_fatal));
        `uvm_info(get_type_name(), $sformatf("Error Messages: ERR_COR %0d, ERR_NONFATAL %0d, ERR_FATAL %0d", n_cor, n_nf, n_fatal), UVM_LOW)
        cor_fault = (fault == F_LCRC) || (fault == F_END_PAD) || (fault == F_ACK_LOST) || (fault == F_REPLAY_ROLL);
        if (!err_msg_en && ((n_cor + n_nf + n_fatal) != 0))
          `uvm_error(get_type_name(), $sformatf("%s: an error Message with every report enable off (6.2.5)", fault.name()))
        if (err_msg_en && cor_fault && (n_cor == 0))
          `uvm_error(get_type_name(), $sformatf("%s with Correctable Error Reporting Enable set: no ERR_COR (6.2.5)", fault.name()))
        if ((n_nf + n_fatal) != 0)
          `uvm_error(get_type_name(), $sformatf("%s: ERR_NONFATAL %0d, ERR_FATAL %0d for a Correctable fault", fault.name(), n_nf, n_fatal))
      end
      if (one.rd[19:17] != 3'b000)
        `uvm_error(get_type_name(), $sformatf("Device Status 0x%04h after %s: an uncorrectable error bit set", one.rd[31:16], fault.name()))
    end

    `uvm_info(get_type_name(),
      $sformatf("%s done: recovery_entries=%0d nak_rx=%0d nak_tx=%0d resent=%0d dut_dup=%0d acks_dropped=%0d accepted=%0d",
                fault.name(), recovery_entries, peer_stat("peer_stat_nak_rx"),
                peer_stat("peer_stat_nak_tx"), peer_stat("peer_stat_resent"),
                peer_stat("peer_stat_dut_dup"), peer_stat("peer_stat_ack_dropped"),
                peer_stat("peer_stat_rx_accepted")), UVM_LOW)
  endtask
endclass : rivet_dl_fault_vseq

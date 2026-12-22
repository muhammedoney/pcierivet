// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Two DLLs back to back, with a link partner that is slow to acknowledge, so
// the retry buffer fills while TLPs are being sent. Checks that
//  - a TLP never pauses between its first and last beat (the MAC cannot
//    fill a gap inside a TLP). The 128- and 256-bit transmitters may leave
//    one cycle before a TLP's last beat, where its LCRC goes in,
//  - the retry buffer never holds back a TLP that has started,
//  - every TLP arrives once, in order and intact,
//  - withheld Acks end in a replay, not in a stuck transmitter.
// DW selects the transmitter: 64 (Gen1/2), 128 (Gen3) or 256 (Gen4).

`timescale 1ns/1ps

module rivet_dll_retry_full_tb #(
  parameter int unsigned DW = 64
);
  import rivet_pkg::*;

  localparam int unsigned KW     = DW / 8;
  localparam int unsigned SLOTS  = 16;
  localparam int unsigned SLOT_B = 544;
  localparam int unsigned MAXLAT = 512;
  localparam int unsigned GAP_OK = (DW == 64) ? 0 : 1;

  logic clk = 1'b0, rst_n = 1'b0;
  always #2 clk = ~clk;

  rivet_mac_dll_sb_t   mac_a, mac_b;
  rivet_dll_mac_tx_beat_t tx_a, tx_b;
  rivet_dll_mac_rx_beat_t rx_a, rx_b;
  logic txv_a, txr_a, txv_b, rxv_a, rxv_b, rxr_b;
  rivet_tl_dll_fc_sb_t tl_fc;
  rivet_dll_tl_fc_sb_t fc_a, fc_b;
  logic [4:0] ev_a, ev_b;

  // Knobs, set by the main program between phases.
  int unsigned lat;          // partner to DUT delay, cycles
  bit          drop_ack;     // partner's DLLPs are lost
  bit          pauses;       // the MAC takes a cycle off at times (SKP)

  function automatic rivet_dll_mac_rx_beat_t to_rx(input rivet_dll_mac_tx_beat_t t);
    rivet_dll_mac_rx_beat_t r;
    r          = '0;
    r.data     = t.data;
    r.keep     = t.keep;
    r.sop      = t.sop;
    r.eop      = t.eop;
    r.pkt_type = t.pkt_type;
    return r;
  endfunction

  logic pause_q;
  always_ff @(posedge clk) pause_q <= pauses && ($urandom_range(15) == 0);
  assign txr_a = rxr_b && !pause_q;
  assign rx_b  = to_rx(tx_a);
  assign rxv_b = txv_a && !pause_q;

  // Partner to DUT: a delay line.
  rivet_dll_mac_rx_beat_t dl_beat [MAXLAT];
  logic                   dl_v    [MAXLAT];
  always_ff @(posedge clk) begin
    dl_beat[0] <= to_rx(tx_b);
    dl_v[0]    <= rst_n && txv_b && !(drop_ack && (fc_a.dl_up === 1'b1));
    for (int unsigned i = 1; i < MAXLAT; i++) begin
      dl_beat[i] <= dl_beat[i-1];
      dl_v[i]    <= rst_n && dl_v[i-1];
    end
  end
  assign rx_a  = dl_beat[lat];
  assign rxv_a = (dl_v[lat] === 1'b1);

  logic [DW-1:0] txd, rxd;
  logic [KW-1:0] txk, rxk;
  logic          txl, txv, txr, rxl, rxv, rxab;

  rivet_dll #(
    .LANES(4), .INITFC_GAP_CYC(2), .UPDATEFC_GAP_CYC(200),
    .REPLAY_TLP_SLOTS(SLOTS), .REPLAY_SLOT_BYTES(SLOT_B), .RX_SLOT_BYTES(SLOT_B),
    .REPLAY_TIMER_CYC(3000), .TL_DATA_W(DW), .TX_DATA_W(DW)
  ) u_a (
    .pclk_i(clk), .rst_ni(rst_n),
    .dll_tx_beat_o(tx_a), .dll_tx_valid_o(txv_a), .dll_tx_ready_i(txr_a),
    .dll_rx_beat_i(rx_a), .dll_rx_valid_i(rxv_a), .dll_rx_ready_o(),
    .mac_to_dll_sb_i(mac_a), .dll_to_mac_sb_o(),
    .tl_to_dll_fc_i(tl_fc), .dll_to_tl_fc_o(fc_a),
    .tl_tx_tdata_i(txd), .tl_tx_tkeep_i(txk), .tl_tx_tlast_i(txl),
    .tl_tx_tvalid_i(txv), .tl_tx_tready_o(txr),
    .tl_rx_tready_i(1'b1), .dbg_event_o(ev_a)
  );

  rivet_dll #(
    .LANES(4), .INITFC_GAP_CYC(2), .UPDATEFC_GAP_CYC(200),
    .REPLAY_TLP_SLOTS(SLOTS), .REPLAY_SLOT_BYTES(SLOT_B), .RX_SLOT_BYTES(SLOT_B),
    .REPLAY_TIMER_CYC(3000), .TL_DATA_W(DW), .TX_DATA_W(DW)
  ) u_b (
    .pclk_i(clk), .rst_ni(rst_n),
    .dll_tx_beat_o(tx_b), .dll_tx_valid_o(txv_b), .dll_tx_ready_i(1'b1),
    .dll_rx_beat_i(rx_b), .dll_rx_valid_i(rxv_b), .dll_rx_ready_o(rxr_b),
    .mac_to_dll_sb_i(mac_b), .dll_to_mac_sb_o(),
    .tl_to_dll_fc_i(tl_fc), .dll_to_tl_fc_o(fc_b),
    .tl_tx_tdata_i('0), .tl_tx_tkeep_i('0), .tl_tx_tlast_i(1'b0),
    .tl_tx_tvalid_i(1'b0), .tl_tx_tready_o(),
    .tl_rx_tdata_o(rxd), .tl_rx_tkeep_o(rxk), .tl_rx_tlast_o(rxl),
    .tl_rx_tvalid_o(rxv), .tl_rx_tready_i(1'b1), .tl_rx_abort_o(rxab),
    .dbg_event_o(ev_b)
  );

  int unsigned errs, gaps, held, n_full, n_rep, n_lcrc, n_sent, n_got;

  function automatic void fail(input string s);
    errs++;
    if (errs <= 10) $display("ERROR %0t: %s", $time, s);
  endfunction

  // ---- wire: no gap inside a TLP ------------------------------------------
  bit in_tlp;
  int unsigned gap_run;
  always @(posedge clk) if (rst_n) begin
    if (in_tlp && !txv_a) begin
      gaps++; gap_run++;
      if (gap_run == GAP_OK + 1) fail("gap inside a TLP on the wire");
    end else gap_run = 0;
    if (txv_a && txr_a && (tx_a.pkt_type == RIVET_MAC_PKT_TLP)) in_tlp = !tx_a.eop;
    if (u_a.cap_v && !u_a.cap_r) begin
      held++;
      if (held <= 3) fail("retry buffer holds back a TLP that has started");
    end
    if (u_a.rep_occ >= 16'(SLOTS - 1)) n_full++;
    if (ev_a[3]) n_rep++;
    if (ev_b[0]) n_lcrc++;
  end

  // ---- scoreboard: bytes and frame ends -----------------------------------
  // A Memory Write header first, so the receiver's length check is happy.
  byte unsigned q_exp [$];
  int unsigned  q_len [$];
  byte unsigned q_rx [$];   // the TLP arriving now
  always @(posedge clk) if (rst_n) begin
    // The receiver starts a TLP before its LCRC and takes a bad or duplicate
    // one back.
    if (rxab) q_rx.delete();
    else if (rxv) begin
      for (int unsigned i = 0; i < KW; i++) if (rxk[i]) q_rx.push_back(rxd[8*i +: 8]);
      if (rxl) begin
        if (q_len.size() == 0) fail("a TLP with nothing expected");
        else begin
          int unsigned l;
          l = q_len.pop_front();
          if (q_rx.size() != l)
            fail($sformatf("TLP %0d has %0d bytes, sent %0d", n_got, q_rx.size(), l));
          for (int unsigned i = 0; i < l; i++) begin
            byte unsigned e;
            e = q_exp.pop_front();
            if ((i < q_rx.size()) && (q_rx[i] !== e))
              fail($sformatf("TLP %0d byte %0d is %02h, sent %02h", n_got, i, q_rx[i], e));
          end
        end
        q_rx.delete();
        n_got++;
      end
    end
  end

  // ---- stimulus -----------------------------------------------------------
  int unsigned sizes [4] = '{1, 4, 32, 128};
  logic txr_s;
  task automatic send(input int unsigned dws);
    byte unsigned b [$];
    b = {8'h40, 8'h00, 8'(dws >> 8), 8'(dws), 8'h01, 8'h00, 8'(n_sent), 8'hFF,
         8'h10, 8'h00, 8'h00, 8'h00};
    if (dws == 1) b[7] = 8'h0F;
    for (int unsigned i = 0; i < 4 * dws; i++) b.push_back(8'($urandom));
    foreach (b[i]) q_exp.push_back(b[i]);
    q_len.push_back(b.size());
    n_sent++;
    #0.1;   // never drive on the clock edge itself
    for (int unsigned o = 0; o < b.size(); o += KW) begin
      txd = '0; txk = '0;
      for (int unsigned i = 0; (i < KW) && (o + i < b.size()); i++) begin
        txd[8*i +: 8] = b[o+i];
        txk[i] = 1'b1;
      end
      txl = (o + KW >= b.size());
      txv = 1'b1;
      do @(posedge clk); while (!txr_s);
      #0.1;
    end
    txv = 1'b0;
  endtask
  always @(negedge clk) txr_s = txr;  // ready as the next edge sees it

  task automatic drain(input string what, input int unsigned cyc);
    int unsigned g;
    g = 0;
    while ((n_got != n_sent || u_a.rep_occ != 0) && (g < cyc)) begin
      @(posedge clk); g++;
    end
    if (n_got != n_sent)
      fail($sformatf("%s: stuck, %0d of %0d TLPs delivered", what, n_got, n_sent));
    else if (u_a.rep_occ != 0)
      fail($sformatf("%s: %0d TLPs never acknowledged", what, u_a.rep_occ));
    $display("  %-28s sent %0d delivered %0d, near-full cycles %0d, gaps %0d, held %0d, replays %0d, bad LCRC %0d",
             what, n_sent, n_got, n_full, gaps, held, n_rep, n_lcrc);
    if (errs != 0) begin
      $display("FAIL: rivet_dll_retry_full_tb DW=%0d, %0d errors", DW, errs);
      $fatal(1);
    end
  endtask

  int unsigned full0, rep0;
  initial begin
    mac_a = '0; tl_fc = '0;
    txv = 0; txd = '0; txk = '0; txl = 0;
    lat = 4; drop_ack = 0; pauses = 0;
    repeat (10) @(posedge clk);
    #0.1 rst_n = 1'b1;
    mac_a.link_up          = 1'b1;
    mac_a.accept_dll_tlp   = 1'b1;
    mac_a.ltssm_state      = RIVET_LTSSM_L0;
    mac_a.negotiated_width = 3'd4;
    wait (fc_a.dl_up && fc_b.dl_up);
    repeat (20) @(posedge clk);
    #0.1;

    // Slow Acks: one size at a time, then random, with and without pauses.
    if (!$test$plusargs("LOST_ONLY")) begin
    lat = 400;
    foreach (sizes[s]) begin
      repeat (60) send(sizes[s]);
      drain($sformatf("Acks 400 late, %0d DW", sizes[s]), 60000);
    end
    pauses = 1;
    for (int unsigned r = 0; r < 40; r++) begin
      lat = $urandom_range(500, 20);
      repeat (50) begin
        send($urandom_range(3) == 0 ? $urandom_range(128, 1) : $urandom_range(8, 1));
        if ($urandom_range(7) == 0) begin repeat ($urandom_range(60)) @(posedge clk); #0.1; end
      end
      wait (n_got == n_sent || errs != 0);
      repeat (1200) @(posedge clk);
      #0.1;
    end
    drain("random sizes and delays", 60000);
    if (n_full == 0) fail("the retry buffer never filled: this run proves nothing");
    if (n_rep != 0)  fail("replay with every Ack delivered");
    end

    // Acks lost while the buffer fills: the replay timer has to recover it.
    lat = 4;
    foreach (sizes[s]) begin
      full0 = n_full; rep0 = n_rep;
      drop_ack = 1;
      fork
        repeat (40) send(sizes[s]);
        begin repeat (2500) @(posedge clk); drop_ack = 0; end
      join_none
      repeat (3000) @(posedge clk);
      drain($sformatf("Acks lost, %0d DW", sizes[s]), 60000);
      wait fork;
      drain($sformatf("Acks lost, %0d DW, rest", sizes[s]), 60000);
      if (n_full == full0) fail("the retry buffer never filled with Acks lost");
      if (n_rep == rep0)   fail("lost Acks did not start a replay");
      #0.1;
    end
    drain("end", 10);
    $display("PASS: rivet_dll_retry_full_tb DW=%0d", DW);
    $finish;
  end
  assign mac_b = mac_a;

  initial begin
    #40ms;
    $display("FAIL: rivet_dll_retry_full_tb DW=%0d timeout, sent %0d delivered %0d", DW, n_sent, n_got);
    $fatal(1);
  end
endmodule : rivet_dll_retry_full_tb

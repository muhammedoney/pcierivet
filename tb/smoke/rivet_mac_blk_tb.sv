// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Ordered sets and scrambling at 8.0 and 16.0 GT/s, from the ordered-set
// transmitter to the PIPE and back to the training-set receiver.
//
//   os_tx -> scrambler -> PIPE adapter -> PIPE   checked symbol by symbol
//   PIPE -> adapter -> descrambler -> os_rx      fed from the same PIPE through
//                                                a model of the PHY's elastic buffer
//
// The checker is tb/common/rivet_blk_model_pkg.sv, written from the standard.
// Packets: every framing token has to start on a DW of the stream, Symbol 0, 4,
// 8 or 12 of a block at x1, and Lane 0 of an even Symbol at x2 (4.2.2.3.2). The
// checker cuts the PIPE words into DWs, reads the tokens and compares the
// packets with those sent; the receiver has to give back the same ones.
//
// The buffer model changes the length of SKP sets (8 to 24 symbols) and drops
// every block until its first EIEOS, as a PHY does before it has block lock. It
// takes 64 words in 65 cycles on transmit and gives 64 in 65 on receive.

`timescale 1ns/1ps

module rivet_mac_blk_tb #(
  parameter int unsigned GEN   = 3,
  parameter int unsigned LANES = 4,
  parameter int unsigned ACTIVE = LANES    // Lanes in the link; the others stay idle
);
  import rivet_pkg::*;
  import rivet_blk_model_pkg::*;

  localparam int unsigned PW   = (GEN == 4) ? 64 : 32;
  localparam int unsigned NS   = PW / 8;
  localparam bit          G4   = (GEN == 4);
  localparam logic [LANES-1:0] ON = LANES'((1 << ACTIVE) - 1);
  localparam logic [2:0]  RATE = G4 ? RIVET_PIPE_RATE_GEN4 : RIVET_PIPE_RATE_GEN3;

  logic clk = 1'b0, rst_n = 1'b0;
  always #2 clk = ~clk;

  int errors = 0;
  task automatic check(input bit ok, input string what);
    if (ok) $display("ok   %s", what);
    else begin
      errors++;
      $display("FAIL %s", what);
    end
  endtask

  // ---- device under test --------------------------------------------------
  logic [2:0]             rate = RIVET_PIPE_RATE_GEN2;
  rivet_mac_os_type_e     os_req = RIVET_MAC_OS_NONE;
  // Equalization fields of the TS1s, Symbol 6 lowest: two sets with the right
  // parity, and one with a wrong parity bit.
  localparam logic [31:0] EQ_A = 32'h0828_0320, EQ_B = 32'h0D1B_00D0, EQ_BAD = EQ_A ^ 32'h8000_0000;
  logic [LANES-1:0]       eq_alt = LANES'(4'b1010);   // Lanes 1 and 3 send EQ_B
  logic                   eq_bad = 1'b0;
  logic [32*LANES-1:0]    tx_eq;
  always_comb for (int l = 0; l < LANES; l++)
    tx_eq[32*l +: 32] = eq_bad ? EQ_BAD : (eq_alt[l] ? EQ_B : EQ_A);
  logic                   cnt_clr = 1'b0, pkt_en = 1'b0;
  rivet_dll_mac_tx_beat_t beat = '0;
  logic                   beat_v = 1'b0, beat_r;
  logic [8*LANES-1:0]     lane_num;
  logic [PW*LANES-1:0]    s_d, c_d, p_d, r_raw, r_d;
  logic [2*LANES-1:0]     s_k, c_k, s_osd, p_hdr, r_k, r_rk;
  logic                   s_v, s_st, s_ps, c_v, c_os, c_st;
  logic [LANES-1:0]       p_v, p_st, r_rv, r_ros, r_rst, r_v, r_os, r_st;
  logic [11:0]            sent;
  logic [LANES-1:0]       ei = '1, p_ei;

  logic [PW*LANES-1:0]    q_d = '0;     // PIPE receive side
  logic [LANES-1:0]       q_v = '0;
  logic [2*LANES-1:0]     q_st = '0, q_hdr = '0;

  always_comb for (int l = 0; l < LANES; l++) lane_num[8*l +: 8] = 8'(l);

  rivet_mac_os_tx #(.LANES(LANES), .PIPE_DATA_WIDTH(PW)) u_tx (
    .pclk_i(clk), .rst_ni(rst_n), .rate_i(rate),
    .os_req_i(os_req), .os_req_valid_i(os_req != RIVET_MAC_OS_NONE), .os_cnt_clr_i(cnt_clr),
    .lane_en_i(ON), .pkt_en_i(pkt_en),
    .tx_link_num_i(8'h5A), .tx_lane_num_i(lane_num), .tx_link_pad_i(1'b0), .tx_lane_pad_i(1'b0),
    .tx_n_fts_i(8'h20), .tx_rate_id_i(8'h1E), .tx_train_ctrl_i(8'h00),
    .tx_ts1_eq_i(tx_eq),
    .dll_tx_beat_i(beat), .dll_tx_valid_i(beat_v), .dll_tx_ready_o(beat_r),
    .sym_data_o(s_d), .sym_datak_o(s_k), .sym_os_d_o(s_osd), .sym_valid_o(s_v),
    .sym_blk_start_o(s_st), .sym_pause_o(s_ps), .os_sent_cnt_o(sent));

  rivet_mac_scrambler #(.LANES(LANES), .PIPE_DATA_WIDTH(PW)) u_scr (
    .pclk_i(clk), .rst_ni(rst_n), .rate_i(rate),
    .data_i(s_d), .datak_i(s_k), .os_d_i(s_osd), .valid_i(s_v), .blk_start_i(s_st), .pause_i(s_ps),
    .lane_en_i(ON), .data_o(c_d), .datak_o(c_k), .valid_o(c_v), .os_o(c_os), .blk_start_o(c_st));

  rivet_mac_pipe_adapter #(.LANES(LANES), .PIPE_DATA_WIDTH(PW)) u_pipe (
    .pclk_i(clk), .rst_ni(rst_n),
    .sym_tx_data_i(c_d), .sym_tx_datak_i(c_k), .sym_tx_valid_i(c_v), .sym_tx_os_i(c_os),
    .sym_tx_start_i(c_st), .txdetectrx_i(1'b0), .txelecidle_i(ei), .rxpolarity_i('0),
    .powerdown_i(2'b00), .rate_i(rate), .as_mac_in_detect_i(1'b0), .as_cdr_hold_req_i(1'b0),
    .as_mac_in_L0_i(1'b0),
    .sym_rx_data_o(r_raw), .sym_rx_datak_o(r_rk), .sym_rx_valid_o(r_rv), .sym_rx_os_o(r_ros),
    .sym_rx_start_o(r_rst),
    .pipe_txdata_o(p_d), .pipe_txdata_valid_o(p_v), .pipe_txstart_block_o(p_st),
    .pipe_txsync_header_o(p_hdr), .pipe_txelecidle_o(p_ei),
    .pipe_rxdata_i(q_d), .pipe_rxdatak_i('0), .pipe_rxdata_valid_i(q_v),
    .pipe_rxstart_block_i(q_st), .pipe_rxsync_header_i(q_hdr),
    .pipe_rxvalid_i('1), .pipe_phystatus_i('0), .pipe_phystatus_rst_i('0),
    .pipe_rxelecidle_i('0), .pipe_rxstatus_i('0));

  rivet_mac_descrambler #(.LANES(LANES), .PIPE_DATA_WIDTH(PW)) u_dsc (
    .pclk_i(clk), .rst_ni(rst_n), .rate_i(rate),
    .data_i(r_raw), .datak_i(r_rk), .valid_i(r_rv), .lane_en_i(ON),
    .os_block_i(r_ros), .block_start_i(r_rst),
    .data_o(r_d), .datak_o(r_k), .valid_o(r_v), .os_block_o(r_os), .block_start_o(r_st));

  logic                   cap_clr = 1'b0;
  logic                   ts1_all, ts2_all, idle_all, ts_any, rx_err;
  logic [7:0]             rx_link, rx_rate;
  logic [LANES-1:0]       eq_v, eq_brk;
  logic [32*LANES-1:0]    rx_eq;
  int                     n_eq = 0, n_eq_bad = 0, n_eq_brk = 0;
  always @(posedge clk) if (rst_n)
    for (int l = 0; l < LANES; l++) begin
      if (eq_v[l]) begin
        n_eq++;
        if (rx_eq[32*l +: 32] != (eq_alt[l] ? EQ_B : EQ_A)) n_eq_bad++;
      end
      if (eq_brk[l]) n_eq_brk++;
    end
  logic [8*LANES-1:0]     rx_lanes;
  rivet_dll_mac_rx_beat_t rb;
  logic                   rbv;
  rivet_mac_os_rx #(.LANES(LANES), .PIPE_DATA_WIDTH(PW)) u_rx (
    .pclk_i(clk), .rst_ni(rst_n), .rate_i(rate),
    .sym_data_i(r_d), .sym_datak_i(r_k), .sym_valid_i(r_v), .os_block_i(r_os),
    .block_start_i(r_st), .rxstatus_i('0), .lane_en_i(ON), .capture_clr_i(cap_clr),
    .ts_lock_all_o(ts1_all), .ts2_cfg_all_o(ts2_all), .idle_all_o(idle_all),
    .ts_rx_any_o(ts_any), .rx_link_num_o(rx_link), .rx_lane_num_o(rx_lanes),
    .rx_rate_id_o(rx_rate), .rx_ts1_eq_vld_o(eq_v), .rx_ts1_eq_break_o(eq_brk), .rx_ts1_eq_o(rx_eq), .rx_err_o(rx_err),
    .dll_rx_beat_o(rb), .dll_rx_valid_o(rbv), .dll_rx_ready_i(1'b1));

  // ---- transmit checker ---------------------------------------------------
  rivet_blk_dec dec [ACTIVE];
  rivet_blk_pace pace = new();
  bit   taken;                 // the PHY takes this word
  logic [PW*LANES-1:0] plain;
  int   n_dllp_tx = 0;

  // Token reader. It takes one DW of the stream after the other.
  typedef logic [7:0] bytes_t [$];
  bytes_t      wire_exp [$];   // packets in the order in which they were sent
  bytes_t      wire_cur;
  int          wire_left = 0;  // DWs of the packet still to come
  bit          wire_eds  = 1'b0;
  int          n_wire_tlp = 0, n_wire_dllp = 0;
  int          n_start [4];    // tokens by the DW of the block, x1 has all four
  string       wire_errs [$];

  // STP token by long division: FCRC over Length, then even parity.
  function automatic logic [31:0] tok_stp(input int len, input logic [11:0] seq);
    logic [14:0] m;
    m = '0;
    for (int i = 0; i < 11; i++) m[14 - i] = len[i];
    for (int i = 14; i >= 4; i--) if (m[i]) m ^= 15'h13 << (i - 4);
    return {seq[7:0], m[3:0], seq[11:8], (^len[10:0]) ^ (^m[3:0]), len[10:4], len[3:0], 4'hF};
  endfunction

  function automatic void wire_err(input string s);
    if (wire_errs.size() < 20) wire_errs.push_back(s);
  endfunction

  function automatic void wire_dw(input logic [31:0] dw, input int pos);
    wire_eds = 1'b0;
    if (wire_left != 0) begin
      for (int i = 0; i < 4; i++) wire_cur.push_back(dw[8*i +: 8]);
      wire_left--;
    end else if (dw == 32'h0) return;
    else if (dw == 32'h0090_801F) begin
      wire_eds = 1'b1;
      if (pos != 3) wire_err($sformatf("EDS in DW %0d of the last Symbols", pos));
      return;
    end else if (dw[15:0] == 16'hACF0) begin
      wire_cur  = '{dw[23:16], dw[31:24]};
      wire_left = 1;
      n_wire_dllp++;
      if (ACTIVE == 1) n_start[pos]++;
    end else if ((dw[3:0] == 4'hF) && (dw == tok_stp({dw[14:8], dw[7:4]}, {dw[19:16], dw[31:24]}))) begin
      wire_cur  = '{{4'h0, dw[19:16]}, dw[31:24]};
      wire_left = int'({dw[14:8], dw[7:4]}) - 1;
      n_wire_tlp++;
      if (ACTIVE == 1) n_start[pos]++;
    end else begin
      wire_err($sformatf("%08h where a token has to start", dw));
      return;
    end
    if (wire_left == 0) begin
      if (wire_exp.size() == 0) wire_err("a packet nobody sent");
      else if (wire_cur != wire_exp.pop_front())
        wire_err($sformatf("packet of %0d bytes is not the one sent", wire_cur.size()));
    end
  endfunction

  always @(posedge clk) if (rst_n && (rate == RATE)) begin
    taken = 1'b0;
    if (p_ei[0]) pace.restart();
    else       taken = pace.cycle(p_v[0]);
    if (taken) begin
      logic [31:0] dw;
      if ((p_ei | ON) != '1 || (p_ei & ON) != '0) wire_err("an idle Lane is not idle");
      for (int s = 0; s < NS; s++)
        for (int l = 0; l < ACTIVE; l++)
          plain[PW*l + 8*s +: 8] = dec[l].sym((s == 0) && p_st[l], p_hdr[2*l +: 2],
                                              p_d[PW*l + 8*s +: 8], G4);
      if (dec[0].kind == BLK_DATA)
        for (int k = 0; k < NS * ACTIVE / 4; k++) begin
          for (int i = 0; i < 4; i++)
            dw[8*i +: 8] = plain[PW*(i % ACTIVE) + 8*((4*k + i) / ACTIVE) +: 8];
          // At x4 and x2 the EDS is the last DW of the block, not of the word.
          wire_dw(dw, (ACTIVE == 1) ? (dec[0].idx / 4 - NS / 4 + k)
                      : (((dec[0].idx == 16) && (k == NS * ACTIVE / 4 - 1)) ? 3 : 0));
        end
      for (int l = 0; l < ACTIVE; l++)
        dec[l].eds = (dec[l].kind == BLK_DATA) && (dec[l].idx == 16) && wire_eds;
    end else if (p_ei[0])
      for (int l = 0; l < ACTIVE; l++) dec[l].restart();
  end

  function automatic int n_errs();
    int n = 0;
    for (int l = 0; l < ACTIVE; l++) n += dec[l].errs.size();
    return n;
  endfunction
  task automatic tx_clean(input string what);
    for (int l = 0; l < ACTIVE; l++)
      for (int i = 0; (i < dec[l].errs.size()) && (i < 3); i++)
        $display("     %s", dec[l].errs[i]);
    check(n_errs() == 0, {what, ": every symbol as in the standard"});
    for (int l = 0; l < ACTIVE; l++) dec[l].errs.delete();
    for (int i = 0; (i < pace.errs.size()) && (i < 3); i++) $display("     %s", pace.errs[i]);
    check(pace.errs.size() == 0, {what, ": no word lost or missing at the PHY"});
    pace.errs.delete();
    for (int i = 0; (i < wire_errs.size()) && (i < 3); i++) $display("     %s", wire_errs[i]);
    check(wire_errs.size() == 0, {what, ": tokens on DW boundaries, packets as sent"});
    wire_errs.delete();
  endtask

  // ---- PHY: elastic buffer ------------------------------------------------
  typedef struct packed {
    logic                st;
    logic [1:0]          hdr;
    logic [PW*LANES-1:0] d;
  } word_t;
  word_t buf_q [$];
  word_t blk [$];
  bit    phy_lock = 1'b0;
  bit    phy_hold = 1'b1;      // fill level before the first word goes out
  int    n_skp = 0;
  int    rx_slot = 0;          // in the middle of a block, not where TX pauses

  // A SKP set of n words of AAh, E1h, and its three last symbols.
  task automatic push_block();
    bit skp, eie;
    skp = (blk[0].hdr == HDR_OS) && (blk[0].d[7:0] == 8'hAA);
    eie = (blk[0].hdr == HDR_OS) && (blk[0].d[7:0] == 8'h00);
    if (eie) phy_lock = 1'b1;
    if (phy_lock) begin
      if (!skp) foreach (blk[i]) buf_q.push_back(blk[i]);
      else begin
        // Total length in PIPE words: 8, 12, 16, 20 or 24 symbols at 8.0 GT/s,
        // 8, 16 or 24 at 16.0 GT/s. The last word has the end symbol.
        static int len3 [6] = '{4, 2, 6, 3, 5, 4};
        static int len4 [3] = '{2, 1, 3};
        int n;
        n = G4 ? len4[n_skp % 3] : len3[n_skp % 6];
        n_skp++;
        for (int i = 0; i < n; i++) begin
          word_t w;
          w     = (i == n - 1) ? blk[blk.size() - 1] : blk[0];
          w.st  = (i == 0);
          w.hdr = blk[0].hdr;
          buf_q.push_back(w);
        end
      end
    end
    blk.delete();
  endtask

  always @(posedge clk) begin
    q_v  <= '0;
    q_st <= '0;
    if (rst_n && (rate == RATE)) begin
      if (p_v[0]) begin
        if (p_st[0]) blk.delete();
        blk.push_back('{st: p_st[0], hdr: p_hdr[1:0], d: p_d});
        if (blk.size() == 16 / NS) push_block();
      end else if (ei[0]) begin
        blk.delete(); phy_lock = 1'b0;
      end
      if (phy_hold && (buf_q.size() >= 12)) phy_hold = 1'b0;
      if (!phy_hold) rx_slot = (rx_slot == 64) ? 0 : (rx_slot + 1);
      if (!phy_hold && (rx_slot != 7) && (buf_q.size() != 0)) begin
        word_t w;
        w = buf_q.pop_front();
        q_v <= ON;
        q_d <= w.d;
        for (int l = 0; l < LANES; l++) begin
          q_st[2*l +: 2]  <= w.st ? 2'b01 : 2'b00;
          q_hdr[2*l +: 2] <= w.hdr;
        end
      end
    end
  end

  // ---- receive side -------------------------------------------------------
  int          n_rxerr = 0, n_dllp = 0, n_bad = 0;
  logic [47:0] exp_d [$];
  int          n_tlp = 0, n_tbad = 0;
  bytes_t      exp_t [$], rx_cur;
  always @(posedge clk) if (rst_n) begin
    if (rx_err && pkt_en) n_rxerr++;
    if (rbv && (rb.pkt_type == RIVET_MAC_PKT_DLLP)) begin
      logic [47:0] e;
      n_dllp++;
      e = (exp_d.size() != 0) ? exp_d.pop_front() : 48'h0;
      if (rb.data[47:0] !== e) n_bad++;
    end else if (rbv) begin
      if (rb.sop) rx_cur.delete();
      for (int i = 0; i < 32; i++) if (rb.keep[i]) rx_cur.push_back(rb.data[8*i +: 8]);
      if (rb.eop) begin
        n_tlp++;
        if (rb.err || (exp_t.size() == 0)) n_tbad++;
        else if (rx_cur != exp_t.pop_front()) n_tbad++;
      end
    end
  end

  task automatic step(input int n);
    repeat (n) @(posedge clk);
    #1;
  endtask
  task automatic blocks(input int n);
    step(n * (16 / NS));
  endtask
  task automatic ask(input rivet_mac_os_type_e t);
    os_req  = t;
    cnt_clr = 1'b1;
    step(1);
    cnt_clr = 1'b0;
  endtask
  task automatic clr_rx();
    cap_clr = 1'b1; step(1); cap_clr = 1'b0;
  endtask
  // Lanes leave Electrical Idle with the first word, three registers later.
  task automatic leave_ei(input rivet_mac_os_type_e t);
    ask(t);
    step(1);
    ei = ~ON;
  endtask
  task automatic enter_ei();
    ask(RIVET_MAC_OS_EIOS);
    wait (sent >= 12'd2);
    #1 os_req = RIVET_MAC_OS_NONE;
    step(3);
    ei = '1;
    blocks(20);
  endtask

  task automatic give_beat();
    beat_v = 1'b1;
    while (!beat_r) step(1);
    step(1);
    beat_v = 1'b0;
  endtask

  task automatic send_dllp();
    beat          = '0;
    beat.data     = {208'h0, 48'({$urandom(), $urandom()})};
    beat.keep     = 32'hFF;
    beat.sop      = 1'b1;
    beat.eop      = 1'b1;
    beat.pkt_type = RIVET_MAC_PKT_DLLP;
    exp_d.push_back(beat.data[47:0]);
    begin
      bytes_t b;
      for (int i = 0; i < 6; i++) b.push_back(beat.data[8*i +: 8]);
      wire_exp.push_back(b);
    end
    n_dllp_tx++;
    give_beat();
  endtask

  // Sequence number, 3 or 4 DW of header, payload and LCRC in full beats.
  task automatic send_tlp(input int seq, input bit hdr4, input int pld_dw);
    bytes_t b;
    int     n;
    b = '{8'(seq >> 8) & 8'h0F, 8'(seq)};
    for (int i = 0; i < 4 * (3 + int'(hdr4) + pld_dw + 1); i++) b.push_back(8'($urandom()));
    b[2] = {1'b0, (pld_dw != 0), hdr4, 5'h0};
    b[4] = {6'h0, 2'(pld_dw >> 8)};
    b[5] = 8'(pld_dw);
    wire_exp.push_back(b);
    exp_t.push_back(b);
    n = b.size();
    for (int o = 0; o < n; o += PW / 2) begin
      beat          = '0;
      beat.pkt_type = RIVET_MAC_PKT_TLP;
      beat.sop      = (o == 0);
      beat.eop      = (o + PW / 2 >= n);
      for (int i = 0; (i < PW / 2) && (o + i < n); i++) begin
        beat.data[8*i +: 8] = b[o + i];
        beat.keep[i]        = 1'b1;
      end
      give_beat();
    end
  endtask

  logic [8*LANES-1:0] on8;
  always_comb for (int l = 0; l < LANES; l++) on8[8*l +: 8] = {8{ON[l]}};

  int eie0, sds0, n_tlp_tx = 0;
  initial begin
    for (int l = 0; l < ACTIVE; l++) dec[l] = new(l);
    step(4);
    rst_n = 1'b1;
    step(4);
    rate = RATE;
    blocks(10);

    // Training after a speed change.
    leave_ei(RIVET_MAC_OS_TS1);
    blocks(600);
    check(dec[0].n_blk[BLK_TS1] >= 560, "TS1s go out");
    check((dec[0].n_blk[BLK_EIEOS] >= 17) && (dec[0].n_blk[BLK_EIEOS] <= 20), "an EIEOS every 32 TS1s");
    check(dec[0].n_blk[BLK_SKP] >= 1, "SKP sets during training");
    tx_clean("TS1");
    check(ts1_all, "receiver: TS1s on every lane");
    check((rx_link == 8'h5A) && (rx_rate == 8'h1E) && ((rx_lanes & on8) == (lane_num & on8)), "receiver: link, lanes and rate");
    check((n_eq >= 560 * ACTIVE) && (n_eq_bad == 0) && (n_eq_brk == 0),
          "receiver: symbols 6 to 9 of every TS1");
    // The fields change at any time, but never inside a TS1.
    for (int i = 0; i < 300; i++) begin
      step(1 + (i % 7));
      eq_alt = ~eq_alt;
    end
    blocks(10);
    check(n_eq_brk == 0, "receiver: TS1 fields never mixed");
    // A TS1 with a wrong parity bit is no TS1.
    eq_bad = 1'b1;
    blocks(40);
    clr_rx();
    n_eq = 0;
    n_eq_brk = 0;
    blocks(40);
    check((n_eq == 0) && (n_eq_brk >= 36 * ACTIVE) && !ts1_all, "receiver: TS1s with wrong parity dropped");
    eq_bad = 1'b0;
    blocks(40);
    check(ts1_all, "receiver: TS1s again");
    clr_rx();
    ask(RIVET_MAC_OS_TS2);
    blocks(100);
    tx_clean("TS2");
    check(ts2_all, "receiver: TS2s on every lane");
    check(!idle_all, "receiver: no Idle during training");

    // Data stream.
    clr_rx();
    sds0 = dec[0].n_blk[BLK_SDS];
    ask(RIVET_MAC_OS_IDLE);
    blocks(20);
    check(idle_all, "receiver: Idle after SDS");
    pkt_en = 1'b1;
    for (int i = 0; i < 6000 * (16 / NS); i++) begin
      if ((i % 7) == 0) send_dllp();
      else              step(1);
    end
    // Without long packets: a SKP set waits for the end of one.
    check((dec[0].gap_min >= 368) && (dec[0].gap_max <= 377),
          $sformatf("SKP every 370 to 375 blocks (%0d to %0d)", dec[0].gap_min, dec[0].gap_max));
    // TLPs of every length and header size, alone and back to back, with
    // DLLPs and pauses between them.
    for (int i = 0; i < 1200; i++) begin
      send_tlp(i, i[0], (i % 100 == 99) ? 256 : ((i % 3 == 0) ? 0 : $urandom_range(20, 1)));
      n_tlp_tx++;
      if ($urandom_range(3) == 0) repeat ($urandom_range(3, 1)) send_dllp();
      if ($urandom_range(3) == 0) step($urandom_range(40, 1));
    end
    blocks(200);
    blocks(20);
    check(dec[0].n_blk[BLK_SDS] == sds0 + 1, "one SDS for one data stream");
    check(dec[0].n_blk[BLK_SKP] >= 16, "SKP sets in the data stream");
    check(pace.n_pause >= 360 * (16 / NS) / 4, $sformatf("%0d pauses for the sync headers", pace.n_pause));
    tx_clean("data");
    check((n_dllp == n_dllp_tx) && (n_bad == 0), $sformatf("receiver: %0d of %0d DLLPs, %0d wrong", n_dllp, n_dllp_tx, n_bad));
    check((wire_exp.size() == 0) && (n_wire_tlp == n_tlp_tx) && (n_wire_dllp == n_dllp_tx),
          $sformatf("%0d TLPs and %0d DLLPs on the link", n_wire_tlp, n_wire_dllp));
    check((n_tlp == n_tlp_tx) && (n_tbad == 0), $sformatf("receiver: %0d of %0d TLPs, %0d wrong", n_tlp, n_tlp_tx, n_tbad));
    if (ACTIVE == 1)    // a word is one DW at 8.0 GT/s and two at 16.0 GT/s
      check((n_start[0] != 0) && (n_start[2] != 0) &&
            (G4 || ((n_start[1] != 0) && (n_start[3] != 0))), "x1: tokens start in the middle of a block too");
    check(n_rxerr == 0, "receiver: no error");
    pkt_en = 1'b0;

    // Recovery: the stream ends in EDS, an EIEOS comes before the first TS1.
    eie0 = dec[0].n_blk[BLK_EIEOS];
    clr_rx();
    ask(RIVET_MAC_OS_TS1);
    blocks(24);
    check(dec[0].n_blk[BLK_EIEOS] == eie0 + 1, "EIEOS after the data stream");
    check(ts1_all, "receiver: TS1s after the data stream");
    blocks(100);
    tx_clean("recovery");

    // Electrical Idle and out again.
    enter_ei();
    check(dec[0].n_blk[BLK_EIOS] >= 1, "EIOS before Electrical Idle");
    phy_hold = 1'b1;
    clr_rx();
    leave_ei(RIVET_MAC_OS_TS1);
    blocks(30);
    check(ts1_all, "receiver: TS1s after Electrical Idle");
    tx_clean("after Electrical Idle");

    // L0s exit: FTS, then SDS and data without a TS.
    enter_ei();
    phy_hold = 1'b1;
    leave_ei(RIVET_MAC_OS_FTS);
    blocks(40);
    ask(RIVET_MAC_OS_IDLE);
    blocks(20);
    check(dec[0].n_blk[BLK_FTS] >= 30, "FTS");
    check(dec[0].kind == BLK_DATA, "data after FTS");
    tx_clean("FTS");

    if (errors != 0) $fatal(1, "FAIL: rivet_mac_blk_tb GEN=%0d LANES=%0d ACTIVE=%0d, %0d checks", GEN, LANES, ACTIVE, errors);
    $display("PASS: rivet_mac_blk_tb GEN=%0d LANES=%0d ACTIVE=%0d", GEN, LANES, ACTIVE);
    $finish;
  end

  initial begin
    #2_000_000;
    $fatal(1, "FAIL: rivet_mac_blk_tb timeout");
  end
endmodule : rivet_mac_blk_tb

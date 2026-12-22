// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Assemble MAC TLP beats, check Seq# / LCRC, deliver payload to TL, schedule ACK/NAK.
//
// Two word-RAM banks. Playback of one frame reads its bank while the next
// frame is captured into the other, so a completion burst is not stored and
// then played back to back. Nothing wider than a word is clocked.

module rivet_dll_tlp_rx #(
  parameter int unsigned SLOT_BYTES = 4128
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  // The link is down (DL_Inactive): sequence numbers start over.
  input  logic        clear_i,
  input  logic        enable_i,

  input  rivet_pkg::rivet_dll_mac_rx_beat_t beat_i,
  input  logic                              beat_valid_i,
  output logic                              beat_ready_o,

  output logic                       tl_valid_o,
  input  logic                       tl_ready_i,
  output logic [63:0]                tl_data_o,
  output logic [7:0]                 tl_keep_o,
  output logic                       tl_last_o,
  output logic [11:0]                tl_seq_o,

  output rivet_pkg::rivet_dllp_req_t ack_req_o,
  output logic                       ack_valid_o,
  input  logic                       ack_ready_i,

  output logic [11:0] last_good_seq_o,
  output logic        lcrc_err_o,
  // One cycle after a cut-through frame fails LCRC and some TLP bytes
  // were already handed to TL.
  // With the TLP's beats: its received length disagrees with its header
  // (Length, TD), so it is Malformed (2.2.2, 2.2.3). Requests only.
  output logic        tl_malf_o,
  output logic        tl_abort_o
);

  import rivet_pkg::*;

  localparam int unsigned MIN_FR  = RIVET_TLP_SEQ_BYTES + RIVET_TLP_LCRC_BYTES;
  localparam int unsigned IDX_W   = 10;
  localparam int unsigned RAM_N   = 2 * (1 << IDX_W);

  typedef enum logic [1:0] {
    CAP_IDLE = 2'd0,
    CAP_RUN  = 2'd1,
    CAP_DEC  = 2'd2
  } cap_e;

  typedef enum logic [1:0] {
    PLAY_IDLE = 2'd0,
    PLAY_PREP = 2'd1,
    PLAY_RUN  = 2'd2
  } play_e;

  cap_e              cap_st_q;
  play_e             play_st_q;
  logic              cap_bank_q;
  logic              play_bank_q;
  logic              bank_ready_q [2];
  // Playback geometry. A frame is 2 sequence bytes, the payload, 4 LCRC bytes,
  // so the payload ends at byte offset E = 2 + payload length. Word 0 gives 6
  // payload bytes, every later word 8, and only the last word can give fewer:
  //   *_lw  = (E - 1) / 8   index of the word holding the last payload byte
  //   *_end = E % 8         payload end in that word (0: all 8 bytes)
  // A frame still being received ends at the last byte that cannot be LCRC.
  logic [IDX_W-1:0]  bank_lw_q [2];
  logic [2:0]        bank_end_q [2];
  logic [11:0]       bank_seq_q [2];

  logic [IDX_W-1:0]  wr_idx_q;
  logic [12:0]       cap_len_q;
  logic [IDX_W-1:0]  cap_lw_q;   // *_lw of a frame whose last beat is in cap_len_q
  logic [11:0]       cap_seq_q;
  logic [11:0]       seq_q;
  logic              cap_ovf_q;
  logic [31:0]       cap_crc_q;
  logic [11:0]       expect_q;
  logic [11:0]       last_good_q;
  logic              lcrc_err_q;
  // A TLP the Physical Layer flagged (a framing error) is discarded and NAKed
  // (3.6.3.1, 4.2.2.3.3). The Nak waits here for a free queue slot.
  // A nullified one (EDB) is dropped the same way, with no Nak.
  logic              phy_err_beat;
  logic              nak_pend_q;
  // NAK_SCHEDULED (3.5.3.1): after a Nak, no other one until the expected TLP
  // arrives. The good TLPs already in flight behind a bad one are out of
  // sequence, and a Nak for each could restart the partner's replay each time.
  logic              nak_sched_q;
  // Requests are stored whole before they play, so their length is checked
  // first; completions still play as they arrive. cap_exp_q: the TLP bytes
  // the header implies (header, payload, digest).
  logic              cap_req_q;
  logic [13:0]       cap_exp_q;
  logic              bank_malf_q [2];
  logic              play_malf_q;
  logic              tl_malf_q;

  (* ram_style = "block" *) logic [63:0] word_ram [0:RAM_N-1];
  logic              ram_we;
  logic [IDX_W:0]    ram_waddr;
  logic [IDX_W:0]    ram_raddr;
  logic [63:0]       ram_wdata;
  logic [63:0]       rd_q;
  logic [IDX_W-1:0]  rd_addr_q;

  logic [47:0]       acc_q;      // bytes 2..7 of the word before
  logic [IDX_W-1:0]  word_idx_q;
  logic [IDX_W-1:0]  play_lw_q;
  logic [2:0]        play_end_q;
  logic              word_v_q;   // rd_q holds word word_idx_q, not yet taken
  logic              w_first_q;  // word_idx_q == 0
  logic              w_last_q;   // word_idx_q == play_lw_q

  logic              can_send;
  logic              emits;      // taking this word completes a TL beat
  logic              play_consume;
  logic              drain;      // only bytes in acc_q are left
  logic              emit;
  logic              rd_issue;
  logic [3:0]        last_n;     // payload bytes up to E in the last word
  logic [2:0]        tail_n;     // last_n - 2
  logic [63:0]       out_data;
  logic [7:0]        out_keep;
  logic              out_last;

  logic              tl_v_q;
  logic [63:0]       tl_data_q;
  logic [7:0]        tl_keep_q;
  logic              tl_last_q;
  // Playback started before LCRC. The last 4 frame bytes stay held.
  logic              play_open_q;
  logic              tl_sent_q;
  logic              tl_abort_q;

  rivet_dllp_req_t   ack_slot_q [2];
  logic [1:0]        ack_n_q;

  logic              bank_blocked;

  assign tl_valid_o      = tl_v_q;
  assign tl_data_o       = tl_data_q;
  assign tl_keep_o       = tl_keep_q;
  assign tl_last_o       = tl_last_q;
  assign tl_seq_o        = seq_q;
  assign ack_valid_o     = ack_n_q != 2'd0;
  assign ack_req_o       = ack_slot_q[0];
  assign last_good_seq_o = last_good_q;
  assign lcrc_err_o      = lcrc_err_q;
  assign tl_abort_o      = tl_abort_q;
  assign tl_malf_o       = tl_malf_q;

  function automatic logic tlp_is_cpl(input logic [7:0] b0);
    return (b0 == RIVET_TLP_B0_CPL) || (b0 == RIVET_TLP_B0_CPLD);
  endfunction
  function automatic logic [13:0] tlp_exp_bytes(input logic [7:0] b0, input logic td,
                                                input logic [9:0] len);
    logic [13:0] n;
    n = b0[5] ? 14'd16 : 14'd12;
    if (b0[6]) n = n + ((len == 10'd0) ? 14'd4096 : {2'b00, len, 2'b00});
    if (td)    n = n + 14'd4;
    return n;
  endfunction

  // A live frame keeps accepting beats into the bank it is already playing.
  assign bank_blocked = bank_ready_q[cap_bank_q] ||
                        ((play_st_q != PLAY_IDLE) && (play_bank_q == cap_bank_q) &&
                         !play_open_q);
  assign beat_ready_o = enable_i &&
                        ((cap_st_q == CAP_IDLE) || (cap_st_q == CAP_RUN)) &&
                        !bank_blocked;

  function automatic logic [7:0] keep_popcount(input logic [7:0] k);
    return 8'(k[0]) + 8'(k[1]) + 8'(k[2]) + 8'(k[3]) +
           8'(k[4]) + 8'(k[5]) + 8'(k[6]) + 8'(k[7]);
  endfunction

  logic        take_beat;
  logic [7:0]  nbytes;
  logic [31:0] crc_next;
  logic [12:0] len_next;

  assign nbytes    = keep_popcount(beat_i.keep);
  assign take_beat = beat_valid_i && beat_ready_o &&
                     (beat_i.pkt_type == RIVET_MAC_PKT_TLP) && !beat_i.err;
  assign phy_err_beat = beat_valid_i && beat_ready_o &&
                        (beat_i.pkt_type == RIVET_MAC_PKT_TLP) && beat_i.err;
  assign len_next  = beat_i.sop ? {5'd0, nbytes} : (cap_len_q + {5'd0, nbytes});
  assign crc_next  = rivet_crc32_fold(
      (take_beat && beat_i.sop) ? 32'hFFFF_FFFF : cap_crc_q,
      beat_i.data, nbytes[3:0]);

  assign ram_we    = take_beat && (beat_i.sop ||
                                   (!cap_ovf_q && (wr_idx_q != IDX_W'(10'h3FF))));
  assign ram_waddr = {cap_bank_q, beat_i.sop ? {IDX_W{1'b0}} : wr_idx_q};
  assign ram_raddr = {play_bank_q, rd_addr_q};
  assign ram_wdata = beat_i.data;

`ifndef SYNTHESIS
  initial begin
    if ((SLOT_BYTES % 8) != 0)
      $error("rivet_dll_tlp_rx SLOT_BYTES (%0d) must be a multiple of 8", SLOT_BYTES);
    for (int unsigned ii = 0; ii < RAM_N; ii++) word_ram[ii] = '0;
  end
`endif

  always_ff @(posedge clk_i) begin
    if (ram_we)
      word_ram[ram_waddr] <= ram_wdata;
  end

  // Synchronous read-data reset. An async BRAM reset fails Versal REQP-2042.
  always_ff @(posedge clk_i) begin
    if (!rst_ni)
      rd_q <= '0;
    else if (rd_issue)
      rd_q <= word_ram[ram_raddr];
  end

  function automatic logic [7:0] low_keep(input logic [2:0] n);
    return 8'((9'd1 << n) - 9'd1);
  endfunction

  // A TL beat is bytes 2..7 of one word and bytes 0..1 of the next. Every word
  // but word 0 therefore completes a beat, and so does a last word 0.
  always_comb begin
    can_send     = !tl_v_q || tl_ready_i;
    emits        = w_last_q || !w_first_q;
    // The last visible word of a frame still being received stays held: the
    // LCRC decision may yet withdraw it, and it can still grow.
    play_consume = (play_st_q == PLAY_RUN) && word_v_q &&
                   !(w_last_q && play_open_q) && (!emits || can_send);
    drain        = (play_st_q == PLAY_RUN) && !word_v_q && can_send;
    emit         = (play_consume && emits) || drain;
    rd_issue     = (play_st_q == PLAY_PREP) || (play_consume && !w_last_q);

    last_n   = {play_end_q == 3'd0, play_end_q};
    tail_n   = 3'(last_n - 4'd2);
    // tail_n bytes are left after the last whole beat, or in a last word 0.
    out_keep = (drain || w_first_q)            ? low_keep(tail_n)
             : (w_last_q && (last_n == 4'd1))  ? 8'h7F : 8'hFF;
    out_data = drain     ? {16'd0, acc_q}
             : w_first_q ? {16'd0, rd_q[63:16]}
             :             {rd_q[15:0], acc_q};
    for (int unsigned i = 0; i < 8; i++)
      if (!out_keep[i]) out_data[8*i +: 8] = 8'd0;
    out_last = drain || (w_last_q && (w_first_q || (last_n <= 4'd2)));
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cap_st_q       <= CAP_IDLE;
      play_st_q      <= PLAY_IDLE;
      cap_bank_q     <= 1'b0;
      play_bank_q    <= 1'b0;
      bank_ready_q[0] <= 1'b0;
      bank_ready_q[1] <= 1'b0;
      bank_lw_q[0]   <= '0;
      bank_lw_q[1]   <= '0;
      bank_end_q[0]  <= '0;
      bank_end_q[1]  <= '0;
      bank_seq_q[0]  <= '0;
      bank_seq_q[1]  <= '0;
      wr_idx_q       <= '0;
      cap_len_q      <= '0;
      cap_lw_q       <= '0;
      cap_seq_q      <= '0;
      seq_q          <= '0;
      cap_ovf_q      <= 1'b0;
      cap_crc_q      <= 32'hFFFF_FFFF;
      expect_q       <= 12'd0;
      last_good_q    <= 12'hFFF;
      lcrc_err_q     <= 1'b0;
      nak_pend_q     <= 1'b0;
      nak_sched_q    <= 1'b0;
      cap_req_q      <= 1'b0;
      cap_exp_q      <= '0;
      bank_malf_q[0] <= 1'b0;
      bank_malf_q[1] <= 1'b0;
      play_malf_q    <= 1'b0;
      tl_malf_q      <= 1'b0;
      rd_addr_q      <= '0;
      acc_q          <= '0;
      word_idx_q     <= '0;
      play_lw_q      <= '0;
      play_end_q     <= '0;
      word_v_q       <= 1'b0;
      w_first_q      <= 1'b1;
      w_last_q       <= 1'b1;
      tl_v_q         <= 1'b0;
      tl_data_q      <= '0;
      tl_keep_q      <= '0;
      tl_last_q      <= 1'b0;
      play_open_q    <= 1'b0;
      tl_sent_q      <= 1'b0;
      tl_abort_q     <= 1'b0;
      ack_slot_q[0]  <= '0;
      ack_slot_q[1]  <= '0;
      ack_n_q        <= 2'd0;
    end else begin
      logic              ready_b0;
      logic              ready_b1;
      logic [IDX_W-1:0]  blw0, blw1;
      logic [2:0]        bend0, bend1;
      logic [11:0]       bseq0, bseq1;
      logic              finish;
      logic              launch;
      logic              launch_b;
      logic [1:0]        ack_n;
      rivet_dllp_req_t   ack0;
      rivet_dllp_req_t   ack1;
      rivet_dllp_req_t   ack_new;
      logic              ack_push;

      logic              launch_live;
      logic              close_live;
      logic              abort_live;
      logic              grow_live;
      logic [13:0]       pld_len;
      logic              bmalf0, bmalf1;
      logic [IDX_W-1:0]  lw_n;

      ready_b0 = bank_ready_q[0];
      ready_b1 = bank_ready_q[1];
      blw0     = bank_lw_q[0];
      blw1     = bank_lw_q[1];
      bend0    = bank_end_q[0];
      bend1    = bank_end_q[1];
      bseq0    = bank_seq_q[0];
      bseq1    = bank_seq_q[1];
      bmalf0   = bank_malf_q[0];
      bmalf1   = bank_malf_q[1];
      finish   = 1'b0;
      launch   = 1'b0;
      launch_b = 1'b0;
      launch_live = 1'b0;
      close_live  = 1'b0;
      abort_live  = 1'b0;
      grow_live   = 1'b0;
      pld_len     = 14'd0;
      ack0     = ack_slot_q[0];
      ack1     = ack_slot_q[1];
      ack_n    = ack_n_q;
      ack_new  = '0;
      ack_push = 1'b0;
      if ((ack_n != 2'd0) && ack_ready_i) begin
        ack0  = ack1;
        ack_n = ack_n - 2'd1;
      end

      lcrc_err_q <= 1'b0;
      tl_abort_q <= 1'b0;

      if (take_beat) begin
`ifndef SYNTHESIS
        if (!beat_i.sop && (cap_len_q[2:0] != 3'b000))
          $error("rivet_dll_tlp_rx: unaligned len=%0d on non-SOP beat", int'(cap_len_q));
        if (!beat_i.eop && (nbytes != 8'd8))
          $error("rivet_dll_tlp_rx: %0d bytes in a beat before the frame's last", nbytes);
        if (beat_i.eop && (beat_i.keep != (8'hFF >> (8 - nbytes))))
          $error("rivet_dll_tlp_rx: keep %02h is not a low prefix of %0d bytes",
                 beat_i.keep, nbytes);
`endif
        cap_len_q <= len_next;
        cap_crc_q <= crc_next;
        wr_idx_q  <= beat_i.sop ? IDX_W'(1) : (wr_idx_q + IDX_W'(1));
        // E = len_next - 4: the frame ends in this word if the beat has more
        // than the 4 LCRC bytes, else in the word before.
        cap_lw_q  <= (beat_i.sop ? '0 : cap_len_q[12:3]) - IDX_W'(!beat_i.keep[4]);
        if (beat_i.sop) begin
          cap_seq_q <= {beat_i.data[3:0], beat_i.data[15:8]};
          cap_req_q <= !tlp_is_cpl(beat_i.data[23:16]);
          cap_exp_q <= tlp_exp_bytes(beat_i.data[23:16], beat_i.data[39],
                                     {beat_i.data[33:32], beat_i.data[47:40]});
          cap_st_q  <= CAP_RUN;
          cap_ovf_q <= 1'b0;
        end
        if (int'(len_next) > SLOT_BYTES)
          cap_ovf_q <= 1'b1;
        // Any beat but the last carries 8 bytes, and up to 4 of them can be
        // LCRC, so E becomes cap_len_q + 4. An oversize frame stops growing:
        // it is dropped at its end.
        grow_live = play_open_q && !beat_i.sop && !beat_i.eop && !cap_ovf_q;
        // One full TL beat (8 bytes) is enough to start. The tail stays held.
        // Not while the last beat of the TLP before still waits for the TL
        // (can_send): withdrawing this frame clears the TL beat register.
        launch_live = !beat_i.sop && !beat_i.eop && !play_open_q && can_send &&
                      (play_st_q == PLAY_IDLE) && (cap_len_q[12:3] != '0) &&
                      !bank_ready_q[0] && !bank_ready_q[1] && !cap_req_q && !cap_ovf_q;
        // The Physical Layer dropped the playing frame without an end (the
        // link went down): withdraw it, or this frame would continue it.
        if (beat_i.sop && play_open_q)
          abort_live = 1'b1;
      end

      if (take_beat && beat_i.eop && play_open_q && !beat_i.sop)
        cap_bank_q <= ~cap_bank_q;

      if (take_beat && beat_i.eop) begin
        cap_st_q <= CAP_DEC;
      end else if (cap_st_q == CAP_DEC) begin
        if (ack_n == 2'd2) begin
          // The ACK/NAK queue is full. Hold the decision for one cycle.
        end else begin
          logic        lcrc_ok;
          logic        seq_ok;
          logic        seq_dup;
          logic [11:0] seq_delta;
          lcrc_ok  = (cap_crc_q == RIVET_LCRC32_RESIDUE) &&
                     (int'(cap_len_q) >= MIN_FR) && !cap_ovf_q;
          seq_ok   = (cap_seq_q == expect_q);
          seq_delta = expect_q - cap_seq_q;
          seq_dup  = lcrc_ok && !seq_ok && (seq_delta != 12'd0) && (seq_delta <= 12'd32);
          pld_len  = (int'(cap_len_q) >= MIN_FR) ? 14'(int'(cap_len_q) - MIN_FR) : 14'd0;
`ifndef SYNTHESIS
          $display("[%t] : TLP RX eop len=%0d seq=%03h expect=%03h crc=%08h ok=%0b seq_ok=%0b dup=%0b",
                   $realtime, int'(cap_len_q), cap_seq_q, expect_q, cap_crc_q,
                   lcrc_ok, seq_ok, seq_dup);
`endif
          cap_ovf_q <= 1'b0;
          cap_len_q <= '0;
          cap_crc_q <= 32'hFFFF_FFFF;
          wr_idx_q  <= '0;
          ack_new   = '0;
          ack_push = 1'b1;
          if (lcrc_ok && seq_ok) begin
            last_good_q    <= cap_seq_q;
            expect_q       <= cap_seq_q + 12'd1;
            nak_sched_q    <= 1'b0;
            ack_new.kind    = RIVET_DLLP_KIND_ACK;
            ack_new.ack_seq = cap_seq_q;
            if (play_open_q) begin
              close_live = 1'b1;
            end else if (pld_len != 14'd0) begin
              bank_lw_q[cap_bank_q]    <= cap_lw_q;
              bank_end_q[cap_bank_q]   <= {~cap_len_q[2], cap_len_q[1:0]};
              bank_seq_q[cap_bank_q]   <= cap_seq_q;
              bank_ready_q[cap_bank_q] <= 1'b1;
              bank_malf_q[cap_bank_q]  <= cap_req_q && (pld_len != cap_exp_q);
              if (cap_bank_q == 1'b0) bmalf0 = cap_req_q && (pld_len != cap_exp_q);
              else                    bmalf1 = cap_req_q && (pld_len != cap_exp_q);
              if (cap_bank_q == 1'b0) begin
                ready_b0 = 1'b1;
                blw0     = cap_lw_q;
                bend0    = {~cap_len_q[2], cap_len_q[1:0]};
                bseq0    = cap_seq_q;
              end else begin
                ready_b1 = 1'b1;
                blw1     = cap_lw_q;
                bend1    = {~cap_len_q[2], cap_len_q[1:0]};
                bseq1    = cap_seq_q;
              end
            end
          end else if (seq_dup) begin
            ack_new.kind    = RIVET_DLLP_KIND_ACK;
            ack_new.ack_seq = last_good_q;
            // A duplicate already playing to the TL is withdrawn, as a bad
            // TLP is: otherwise its bytes run into the next TLP (3.5.2.1).
            if (play_open_q)
              abort_live = 1'b1;
          end else begin
            lcrc_err_q      <= !lcrc_ok;
            ack_new.kind    = RIVET_DLLP_KIND_NAK;
            ack_new.ack_seq = last_good_q;
            ack_push        = !nak_sched_q;
            nak_sched_q     <= 1'b1;
            if (play_open_q)
              abort_live = 1'b1;
          end
          if (ack_push) begin
            if (ack_n == 2'd0) ack0 = ack_new;
            else               ack1 = ack_new;
            ack_n = ack_n + 2'd1;
          end
          cap_st_q <= CAP_IDLE;
        end
      end

      if (phy_err_beat) begin
        // A nullified TLP (EDB) is dropped with no Nak (3.6.3.1).
        if (!beat_i.nullified && !nak_sched_q) begin
          nak_pend_q  <= 1'b1;
          nak_sched_q <= 1'b1;
        end
        if (cap_st_q == CAP_RUN) begin
          cap_st_q        <= CAP_IDLE;
          cap_ovf_q       <= 1'b0;
          cap_len_q       <= '0;
          cap_crc_q       <= 32'hFFFF_FFFF;
          wr_idx_q        <= '0;
          if (play_open_q)
            abort_live = 1'b1;
        end
      end else if (nak_pend_q && (cap_st_q != CAP_DEC) && (ack_n != 2'd2)) begin
        ack_new         = '0;
        ack_new.kind    = RIVET_DLLP_KIND_NAK;
        ack_new.ack_seq = last_good_q;
        if (ack_n == 2'd0) ack0 = ack_new;
        else               ack1 = ack_new;
        ack_n      = ack_n + 2'd1;
        nak_pend_q <= 1'b0;
      end

      if (play_st_q == PLAY_PREP) begin
        // The previous TLP's last beat can still be waiting here. Once
        // accepted it must drop, or the TL sees it again as a new TLP.
        if (tl_v_q && tl_ready_i)
          tl_v_q <= 1'b0;
        word_v_q  <= 1'b1;
        rd_addr_q <= IDX_W'(1);
        play_st_q <= PLAY_RUN;
      end else if (play_st_q == PLAY_RUN) begin
        if (play_consume) begin
          acc_q      <= rd_q[63:16];
          word_v_q   <= !w_last_q;
          w_first_q  <= 1'b0;
          word_idx_q <= rd_addr_q;
          rd_addr_q  <= rd_addr_q + IDX_W'(1);
          tl_sent_q  <= 1'b1;
        end
        if (emit) begin
          tl_data_q <= out_data;
          tl_keep_q <= out_keep;
          tl_last_q <= out_last;
          tl_malf_q <= play_malf_q;
          tl_v_q    <= 1'b1;
          finish     = out_last;
        end else if (tl_v_q && tl_ready_i) begin
          // The next word is held, but the beat already presented has been
          // accepted. Leaving tvalid set makes the skid take it again.
          tl_v_q <= 1'b0;
        end
        if (finish)
          play_st_q <= PLAY_IDLE;
      end else if (tl_v_q && tl_ready_i) begin
        tl_v_q <= 1'b0;
      end

      if (((play_st_q == PLAY_IDLE) || finish) && (play_st_q != PLAY_PREP)) begin
        if (ready_b0) begin
          launch   = 1'b1;
          launch_b = 1'b0;
        end else if (ready_b1) begin
          launch   = 1'b1;
          launch_b = 1'b1;
        end
      end
      if (launch) begin
        play_bank_q <= launch_b;
        play_lw_q   <= launch_b ? blw1 : blw0;
        play_end_q  <= launch_b ? bend1 : bend0;
        seq_q       <= launch_b ? bseq1 : bseq0;
        play_malf_q <= launch_b ? bmalf1 : bmalf0;
        bank_ready_q[launch_b] <= 1'b0;
        word_idx_q  <= '0;
        w_first_q   <= 1'b1;
        word_v_q    <= 1'b0;
        rd_addr_q   <= '0;
        play_st_q   <= PLAY_PREP;
        if (bank_ready_q[cap_bank_q] || (cap_bank_q == launch_b))
          cap_bank_q <= ~launch_b;
      end else if (finish && bank_ready_q[cap_bank_q]) begin
        cap_bank_q <= ~cap_bank_q;
      end

      if (launch_live) begin
        play_open_q <= 1'b1;
        play_bank_q <= cap_bank_q;
        play_lw_q   <= cap_len_q[12:3];
        play_end_q  <= 3'd4;
        seq_q       <= cap_seq_q;
        play_malf_q <= 1'b0;
        word_idx_q  <= '0;
        w_first_q   <= 1'b1;
        word_v_q    <= 1'b0;
        rd_addr_q   <= '0;
        tl_sent_q   <= 1'b0;
        play_st_q   <= PLAY_PREP;
      end else if (grow_live) begin
        play_lw_q   <= cap_len_q[12:3];
      end
      if (close_live) begin
        play_open_q <= 1'b0;
        play_lw_q   <= cap_lw_q;
        play_end_q  <= {~cap_len_q[2], cap_len_q[1:0]};
      end
      if (abort_live) begin
        play_open_q <= 1'b0;
        play_st_q   <= PLAY_IDLE;
        word_v_q    <= 1'b0;
        tl_v_q      <= 1'b0;
        tl_last_q   <= 1'b0;
        tl_abort_q  <= tl_sent_q;
      end

      // word_idx_q == play_lw_q for the next cycle. Both word indexes are
      // compared before play_consume picks one. A launch needs no case here:
      // PLAY_PREP follows it, and sets this from the new play_lw_q.
      lw_n     = close_live ? cap_lw_q : grow_live ? cap_len_q[12:3] : play_lw_q;
      w_last_q <= play_consume ? (rd_addr_q == lw_n) : (word_idx_q == lw_n);

      ack_slot_q[0] <= ack0;
      ack_slot_q[1] <= ack1;
      ack_n_q       <= ack_n;
      // DL_Inactive: NEXT_RCV_SEQ and the ACK/NAK state start over (3.2.1).
      if (clear_i) begin
        expect_q      <= 12'd0;
        nak_pend_q    <= 1'b0;
        nak_sched_q   <= 1'b0;
        last_good_q   <= 12'hFFF;
        lcrc_err_q    <= 1'b0;
        ack_slot_q[0] <= '0;
        ack_slot_q[1] <= '0;
        ack_n_q       <= 2'd0;
      end
    end
  end

`ifndef SYNTHESIS
  always @(posedge clk_i)
    if (rst_ni && (play_st_q == PLAY_RUN)) begin
      if (w_first_q !== (word_idx_q == '0))
        $error("rivet_dll_tlp_rx: w_first_q %0b at word_idx %0d", w_first_q, word_idx_q);
      if (word_v_q && (w_last_q !== (word_idx_q == play_lw_q)))
        $error("rivet_dll_tlp_rx: w_last_q %0b at word %0d of 0..%0d",
               w_last_q, word_idx_q, play_lw_q);
      if (word_v_q && ((word_idx_q > play_lw_q) || (rd_addr_q !== word_idx_q + IDX_W'(1))))
        $error("rivet_dll_tlp_rx: word %0d of 0..%0d, next read %0d",
               word_idx_q, play_lw_q, rd_addr_q);
      if (!word_v_q && (play_open_q || (last_n <= 4'd2)))
        $error("rivet_dll_tlp_rx: drain with no bytes left, or of an open frame");
      // The word being played is stored: a frame's visible end trails its capture.
      if (play_open_q && (play_bank_q == cap_bank_q) && !cap_ovf_q && (word_idx_q >= wr_idx_q))
        $error("rivet_dll_tlp_rx: playing word %0d, %0d stored", word_idx_q, wr_idx_q);
    end
`endif

endmodule : rivet_dll_tlp_rx

// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Frame a TL payload with Seq# + LCRC and emit 8-byte MAC beats.
// Beats are cut through: bytes go out while later payload beats are
// still arriving. Replay capture copies the emitted bytes. Replay
// itself still plays the captured byte stream one 64-bit word at a time.

module rivet_dll_tlp_tx #(
  parameter int unsigned SLOT_BYTES = 160
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  // The link is down (DL_Inactive): sequence numbers start over.
  input  logic        clear_i,
  input  logic        enable_i,
  input  logic        start_hold_i = 1'b0,  // no new TLP may start; an open one finishes
  input  logic        replay_en_i,

  input  logic        tl_valid_i,
  output logic        tl_ready_o,
  input  logic [15:0] tl_len_i,
  input  logic        tl_last_i,
  input  logic [63:0] tl_word_i,
  output logic [15:0] tl_word_idx_o,

  input  logic         replay_valid_i,
  output logic         replay_ready_o,
  input  logic [11:0]  replay_seq_i,
  input  logic [15:0]  replay_len_i,
  input  logic [63:0]  replay_word_i,
  output logic [15:0]  replay_word_idx_o,

  output logic         cap_valid_o,
  input  logic         cap_ready_i,
  output logic [63:0]  cap_data_o,
  output logic         cap_last_o,
  output logic [11:0]  cap_seq_o,
  output logic [15:0]  cap_len_o,

  output rivet_pkg::rivet_dll_mac_tx_beat_t beat_o,
  output logic                              beat_valid_o,
  input  logic                              beat_ready_i,

  output logic         idle_o,
  output logic [11:0]  next_tx_seq_o
);

  import rivet_pkg::*;

  localparam int unsigned BEAT_B = 8;
  // Sequence skew, one beat, and the LCRC, with room for the beat
  // already waiting on the MAC.
  localparam int unsigned ACC_B  = 40;

  typedef enum logic [1:0] {
    ST_IDLE = 2'd0,
    ST_LIVE = 2'd1,
    ST_EMIT = 2'd2
  } state_e;

  state_e       state_q;
  logic [11:0]  seq_q, next_seq_q;
  logic [31:0]  crc_q;
  logic [15:0]  rem_q, pay_q;
  logic [15:0]  word_idx_q;
  logic [ACC_B*8-1:0] acc_q;
  logic [5:0]   acc_n_q;
  // Bytes from the front of acc through the end of the frame. 0 means
  // the open frame has not taken its last beat yet.
  logic [5:0]   eop_n_q;
  logic [5:0]   eop2_n_q;
  logic         pkt_q;
  logic [11:0]  cseq0_q, cseq1_q;
  logic [15:0]  clen0_q, clen1_q;
  logic [1:0]   cnum_q;
  logic [63:0]  hold_q;
  logic [63:0]  cap_acc_q;
  logic [3:0]   cap_n_q;
  logic         cap_pend_q, cap_last_q;
  logic [63:0]  cap_word_q;
  logic [11:0]  cap_seq_q;
  logic [15:0]  cap_len_q;
  logic         pref_q, emit_sop_q, replay_q;
  logic         start_rp;

  logic         cap_free;
  logic         live_v;
  logic         live_eop;
  logic [3:0]   live_n;
  logic         live_cand, live_eop_c;
  logic [3:0]   live_n_c;
  // The live-beat candidate is registered: computed at the end of each cycle
  // from the next acc_n_q, eop_n_q, lcrc_pend_q and state_q, so the compares
  // do not sit in front of the accumulator shift, the CRC and tl_ready_o.
  logic         live_cand_q, live_eop_q;
  logic [3:0]   live_n_q;
  logic         tl_ready_t, tl_ready_nt;
  // Room for one more TL word, in acc and in the TLP's retry slot, if no live
  // beat leaves (nt) or if it does (t). Registered like the live beat; not used
  // while an LCRC is pending.
  logic         room_nt_q, room_t_q;
  logic         lcrc_pend_q;
  logic [ACC_B*8-1:0] eff_acc;   // accumulator with a pending LCRC placed
  logic         third_frame;

  assign next_tx_seq_o = next_seq_q;
  assign idle_o        = (state_q == ST_IDLE) && !cap_pend_q && (acc_n_q == 6'd0);
  assign cap_valid_o   = cap_pend_q;
  assign cap_data_o    = cap_word_q;
  assign cap_last_o    = cap_last_q;
  assign cap_seq_o     = cap_seq_q;
  assign cap_len_o     = cap_len_q;
  assign tl_word_idx_o = 16'd0;

  assign start_rp = (state_q == ST_IDLE) && pref_q && replay_en_i &&
                    replay_valid_i && !cap_pend_q && (acc_n_q == 6'd0) &&
                    !lcrc_pend_q;

  // The retry RAM reads one cycle late. In ST_EMIT, word_idx_q - 1 is the
  // word the next accepted beat loads: keep it addressed until that beat
  // goes, so a stalled beat (a SKP, say) does not skip a word.
  assign replay_word_idx_o = start_rp ? 16'd1 :
                             (state_q != ST_EMIT) ? 16'd0 :
                             ((rem_q != 16'd0) && beat_ready_i) ? word_idx_q : (word_idx_q - 16'd1);

  // In ST_EMIT the beat is valid while rem_q != 0 and ends at rem_q <= 8
  // (see beat_o): written from rem_q so the RAM address and this ready do
  // not depend on the live-beat logic.
  assign replay_ready_o = (state_q == ST_EMIT) && (rem_q != 16'd0) && (rem_q <= 16'd8) &&
                          beat_ready_i;

  assign cap_free = !cap_pend_q || cap_ready_i;

  typedef struct packed {
    logic       cand;
    logic [3:0] n;
    logic       eop;
  } live_r_t;

  // The live beat for a given state, byte count, frame end and pending LCRC
  // (which adds 4 bytes and, if the frame has no end yet, ends it there).
  function automatic live_r_t live_calc(input state_e     st,
                                        input logic [5:0] an,
                                        input logic [5:0] eop_n,
                                        input logic       lp);
    logic [5:0] e_an, e_eop;
    live_r_t    r;
    e_an  = lp ? (an + 6'd4) : an;
    e_eop = (lp && (eop_n == 6'd0)) ? (an + 6'd4) : eop_n;
    r = '0;
    if ((st != ST_EMIT) && (e_an != 6'd0)) begin
      if ((e_an >= 6'(BEAT_B)) && ((e_eop == 6'd0) || (e_eop > 6'(BEAT_B)))) begin
        r.cand = 1'b1;
        r.n    = 4'(BEAT_B);
      end else if ((e_eop != 6'd0) && (e_eop <= 6'(BEAT_B)) && (e_an >= e_eop)) begin
        r.cand = 1'b1;
        r.n    = e_eop[3:0];
        r.eop  = 1'b1;
      end
    end
    return r;
  endfunction

  // {room if the live beat leaves, room if it does not}
  // A new packet needs 2 sequence bytes + an 8-byte beat + 4 LCRC bytes.
  // An open packet needs at most one more beat and the LCRC.
  function automatic logic [1:0] room_calc(input logic [5:0] an,
                                           input logic [3:0] n,
                                           input logic       pkt,
                                           input logic [15:0] pay);
    logic [7:0] add;
    logic       slot;
    add  = pkt ? 8'd12 : 8'd14;
    slot = (pay + {8'h0, add}) <= 16'(SLOT_BYTES);
    return {slot && (({2'b0, 6'(an - {2'b0, n})} + add) <= 8'(ACC_B)),
            slot && (({2'b0, an} + add) <= 8'(ACC_B))};
  endfunction

  // The live beat from registers alone; cap_free, which depends on the retry
  // buffer's ready, only enables it.
  always_comb begin
    live_cand  = live_cand_q;
    live_n_c   = live_n_q;
    live_eop_c = live_eop_q;
    live_v   = live_cand && cap_free;
    live_n   = live_v ? live_n_c : 4'd0;
    live_eop = live_v && live_eop_c;
  end

  // TL ready for both outcomes of the live beat; the late decision picks.
  always_comb begin
    logic tl_base;
    third_frame = !pkt_q && (eop2_n_q != 6'd0);
    tl_base     = enable_i && (pkt_q || !start_hold_i) && !replay_en_i && !start_rp && !lcrc_pend_q &&
                  (state_q != ST_EMIT) && !third_frame;
    tl_ready_nt = tl_base && room_nt_q;
    tl_ready_t  = tl_base && room_t_q;
    tl_ready_o  = (live_v && beat_ready_i) ? tl_ready_t : tl_ready_nt;
  end

  function automatic logic [7:0] len_to_keep8(input logic [15:0] n);
    if (n >= 16'd8) return 8'hFF;
    unique case (n[2:0])
      3'd1: return 8'h01;
      3'd2: return 8'h03;
      3'd3: return 8'h07;
      3'd4: return 8'h0F;
      3'd5: return 8'h1F;
      3'd6: return 8'h3F;
      3'd7: return 8'h7F;
      default: return 8'h00;
    endcase
  endfunction

  typedef struct packed {
    logic [63:0] acc;
    logic [3:0]  acc_n;
    logic        pend;
    logic [63:0] word;
    logic        word_last;
  } pack_r_t;

  function automatic pack_r_t pack_bytes(
      input logic [63:0] acc_in,
      input logic [3:0]  acc_n_in,
      input logic [63:0] src,
      input logic [3:0]  n,
      input logic        last);
    logic [127:0] wide;
    logic [4:0]   sum;
    pack_r_t r;
    wide = {64'h0, acc_in};
    for (int unsigned i = 0; i < 8; i++) begin
      if (4'(i) < n)
        wide[8*(32'(acc_n_in) + i) +: 8] = src[8*i +: 8];
    end
    sum = {1'b0, acc_n_in} + {1'b0, n};
    r = '0;
    if (sum >= 5'd8) begin
      r.pend      = 1'b1;
      r.word      = wide[63:0];
      r.acc       = wide[127:64];
      r.acc_n     = 4'(sum - 5'd8);
      r.word_last = last && (sum == 5'd8);
    end else if (last && (sum != 5'd0)) begin
      r.pend      = 1'b1;
      r.word      = wide[63:0];
      r.word_last = 1'b1;
    end else begin
      r.acc   = wide[63:0];
      r.acc_n = sum[3:0];
    end
    return r;
  endfunction

  function automatic logic [ACC_B*8-1:0] append_bytes(
      input logic [ACC_B*8-1:0] acc_in,
      input logic [5:0]         n0,
      input logic [63:0]        src,
      input logic [3:0]         n);
    logic [ACC_B*8-1:0] a;
    a = acc_in;
    for (int unsigned i = 0; i < 8; i++) begin
      if (4'(i) < n)
        a[8*(32'(n0) + i) +: 8] = src[8*i +: 8];
    end
    return a;
  endfunction

  // A pending LCRC is already part of what can leave this cycle: the TLP's
  // frame must not pause on the MAC side while it is placed.
  always_comb begin
    eff_acc = acc_q;
    if (lcrc_pend_q)
      eff_acc = append_bytes(acc_q, acc_n_q, {32'h0, ~crc_q}, 4'd4);
  end

  always_comb begin
    beat_o          = '0;
    beat_o.pkt_type = RIVET_MAC_PKT_TLP;
    beat_valid_o    = 1'b0;
    if (state_q == ST_EMIT) begin
      if (rem_q != 16'd0) begin
        beat_valid_o = 1'b1;
        beat_o.sop   = emit_sop_q;
        beat_o.eop   = (rem_q <= 16'd8);
        beat_o.keep  = len_to_keep8(rem_q);
        beat_o.data  = hold_q;
      end
    end else if (live_v) begin
      beat_valid_o = 1'b1;
      beat_o.sop   = emit_sop_q;
      beat_o.eop   = live_eop;
      beat_o.keep  = len_to_keep8(16'(live_n));
      beat_o.data  = eff_acc[63:0];
    end
  end

  // Working state of the LIVE path, so the beat-out and TL-append steps can
  // run as functions on a copy (see the late select in the always_ff).
  typedef struct packed {
    logic [ACC_B*8-1:0] acc;
    logic [5:0]   an;
    logic [5:0]   eop_n;
    logic [5:0]   eop2;
    logic [31:0]  crc;
    logic         pkt;
    logic         sop;
    logic [15:0]  pay;
    logic [11:0]  seq;
    logic [11:0]  nseq;
    logic [63:0]  cap_acc;
    logic [3:0]   cap_n;
    logic         cap_pend;
    logic         cap_last;
    logic [63:0]  cap_word;
    logic [11:0]  cap_seq;
    logic [15:0]  cap_len;
    logic [11:0]  cseq0, cseq1;
    logic [15:0]  clen0, clen1;
    logic [1:0]   cnum;
    logic         lpend;     // last word taken, LCRC goes in next cycle
  } tx_st_t;

  // A live beat of live_n bytes leaves for the MAC.
  function automatic tx_st_t tx_live_step(input tx_st_t s_in,
                                          input logic [3:0] n_out,
                                          input logic       eop_out);
    tx_st_t s;
    s = s_in;
    begin
    pack_r_t pk;
    pk = pack_bytes(s.cap_acc, s.cap_n, s.acc[63:0], n_out, eop_out);
    s.cap_acc = pk.acc;
    s.cap_n   = pk.acc_n;
    if (pk.pend) begin
      s.cap_pend = 1'b1;
      s.cap_word = pk.word;
      s.cap_last = pk.word_last;
      s.cap_seq  = s.cseq0;
      s.cap_len  = s.clen0;
    end
    s.acc = s.acc >> (32'(n_out) * 8);
    s.an  = s.an - {2'b0, n_out};
    if (eop_out) begin
      logic closed_tail;
      closed_tail = (s.eop2 != 6'd0);
      if (closed_tail)
        s.eop_n = s.eop2 - {2'b0, n_out};
      else
        s.eop_n = '0;
      s.eop2    = '0;
      s.pkt     = (s.an != 6'd0) && !closed_tail;
      s.sop     = 1'b1;
      s.cap_acc = '0;
      s.cap_n   = '0;
      if (s.cnum != 2'd0) begin
        s.cseq0 = s.cseq1;
        s.clen0 = s.clen1;
        s.cnum  = s.cnum - 2'd1;
      end
    end else begin
      s.sop = 1'b0;
      if (s.eop_n != 6'd0)
        s.eop_n = s.eop_n - {2'b0, n_out};
      if (s.eop2 != 6'd0)
        s.eop2 = s.eop2 - {2'b0, n_out};
    end
    end
    return s;
  endfunction

  // One TL word arrives (accept), with the sequence number in front of a
  // new TLP and the LCRC after its last word.
  // crc_cont / crc_new: the word folded into the open frame's CRC, or into a
  // new frame's (after its sequence number). Both are computed outside, from
  // registers: only the choice between them depends on this cycle.
  function automatic tx_st_t tx_tl_step(input tx_st_t        s_in,
                                        input logic          accept,
                                        input logic [15:0]   len_in,
                                        input logic [63:0]   word_in,
                                        input logic          last_in,
                                        input logic [31:0]   crc_cont,
                                        input logic [31:0]   crc_new);
    tx_st_t s;
    s = s_in;
    if (accept) begin
    logic [3:0]  nb;
    nb = (len_in >= 16'd8) ? 4'd8 : len_in[3:0];
    if (nb != 4'd0) begin
      if (!s.pkt) begin
        logic        at_front;
        logic [15:0] seq_w;
        at_front = (s.an == 6'd0);
        seq_w = rivet_tlp_seq_bytes(s.nseq);
        s.seq   = s.nseq;
        s.nseq  = s.nseq + 12'd1;
        s.acc   = append_bytes(s.acc, s.an, {48'h0, seq_w}, 4'd2);
        s.an    = s.an + 6'd2;
        s.pay   = 16'd2;
        s.pkt   = 1'b1;
        if (at_front)
          s.sop = 1'b1;
      end
      s.crc = s_in.pkt ? crc_cont : crc_new;
      s.acc = append_bytes(s.acc, s.an, word_in, nb);
      s.an  = s.an + {2'b0, nb};
      s.pay = s.pay + 16'(nb);
      if (last_in)
        s.lpend = 1'b1;
    end
    end
    return s;
  endfunction

  // The cycle after a TLP's last word: its LCRC (from the registered CRC)
  // goes in at a registered offset. Folding the last word and placing its
  // CRC in the same cycle does not fit 4 ns.
  function automatic tx_st_t tx_lcrc_step(input tx_st_t s_in);
    tx_st_t s;
    logic [31:0] lcrc;
    s = s_in;
    if (s.lpend) begin
        lcrc = ~s.crc;
        s.acc  = append_bytes(s.acc, s.an, {32'h0, lcrc}, 4'd4);
        s.an   = s.an + 6'd4;
        if (s.eop_n == 6'd0)
          s.eop_n = s.an;
        else
          s.eop2 = s.an;
        s.pay = s.pay + 16'(RIVET_TLP_LCRC_BYTES);
        if (s.cnum == 2'd0) begin
          s.cseq0 = s.seq;
          s.clen0 = s.pay;
        end else begin
          s.cseq1 = s.seq;
          s.clen1 = s.pay;
        end
        s.cnum = s.cnum + 2'd1;
        s.pkt  = 1'b0;
        s.pay  = '0;
        s.lpend = 1'b0;
    end
    return s;
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= ST_IDLE;
      seq_q        <= '0;
      next_seq_q   <= '0;
      crc_q        <= 32'hFFFF_FFFF;
      rem_q        <= '0;
      pay_q        <= '0;
      word_idx_q   <= '0;
      acc_q        <= '0;
      acc_n_q      <= '0;
      eop_n_q      <= '0;
      eop2_n_q     <= '0;
      pkt_q        <= 1'b0;
      cseq0_q      <= '0;
      cseq1_q      <= '0;
      clen0_q      <= '0;
      clen1_q      <= '0;
      cnum_q       <= '0;
      hold_q       <= '0;
      cap_acc_q    <= '0;
      cap_n_q      <= '0;
      cap_pend_q   <= 1'b0;
      cap_last_q   <= 1'b0;
      cap_word_q   <= '0;
      cap_seq_q    <= '0;
      cap_len_q    <= '0;
      pref_q       <= 1'b0;
      emit_sop_q   <= 1'b0;
      replay_q     <= 1'b0;
      lcrc_pend_q  <= 1'b0;
      live_cand_q  <= 1'b0;
      live_n_q     <= '0;
      live_eop_q   <= 1'b0;
      room_nt_q    <= 1'b1;
      room_t_q     <= 1'b1;
    end else begin
      // Next state_q, acc_n_q, eop_n_q, lcrc_pend_q, for live_*_q.
      state_e       st_n;
      logic [5:0]   an_n, eopn_n;
      logic         lp_n;
      live_r_t      lr;
      live_r_t      lr_live;   // the late-select branch's next live beat
      logic         in_live;
      logic [1:0]   room_live; // and its room for a TL word
      logic [ACC_B*8-1:0] acc;
      logic [5:0]   an;
      logic [5:0]   eop_n;
      logic [5:0]   eop2;
      logic [31:0]  crc;
      logic         pkt;
      logic         sop;
      logic [15:0]  pay;
      logic [11:0]  seq;
      logic [11:0]  nseq;
      logic [63:0]  cap_acc;
      logic [3:0]   cap_n;
      logic         cap_pend;
      logic         cap_last;
      logic [63:0]  cap_word;
      logic [11:0]  cap_seq;
      logic [15:0]  cap_len;
      logic [11:0]  cseq0, cseq1;
      logic [15:0]  clen0, clen1;
      logic [1:0]   cnum;
      logic         lpend;

      acc      = acc_q;
      an       = acc_n_q;
      eop_n    = eop_n_q;
      eop2     = eop2_n_q;
      crc      = crc_q;
      pkt      = pkt_q;
      sop      = emit_sop_q;
      pay      = pay_q;
      seq      = seq_q;
      nseq     = next_seq_q;
      cap_acc  = cap_acc_q;
      cap_n    = cap_n_q;
      cap_pend = cap_pend_q;
      cap_last = cap_last_q;
      cap_word = cap_word_q;
      cap_seq  = cap_seq_q;
      cap_len  = cap_len_q;
      cseq0    = cseq0_q;
      cseq1    = cseq1_q;
      clen0    = clen0_q;
      clen1    = clen1_q;
      cnum     = cnum_q;
      st_n     = state_q;
      an_n     = acc_n_q;
      eopn_n   = eop_n_q;
      lp_n     = lcrc_pend_q;
      in_live  = 1'b0;
      lr_live  = '0;
      room_live = '0;

      if (cap_pend_q && cap_ready_i)
        cap_pend = 1'b0;

      if (state_q == ST_IDLE)
        pref_q <= 1'b1;
      else
        pref_q <= 1'b0;

      if (state_q == ST_EMIT) begin
        if (beat_valid_o && beat_ready_i) begin
          logic [15:0] take;
          take       = (rem_q >= 16'd8) ? 16'd8 : rem_q;
          sop        = 1'b0;
          rem_q     <= rem_q - take;
          if (rem_q <= 16'd8) begin
            state_q  <= ST_IDLE;
            replay_q <= 1'b0;
            st_n      = ST_IDLE;
          end else begin
            hold_q     <= replay_word_i;
            word_idx_q <= word_idx_q + 16'd1;
          end
        end
        emit_sop_q <= sop;
      end else if (start_rp) begin
        seq          = replay_seq_i;
        rem_q       <= replay_len_i;
        hold_q      <= replay_word_i;
        word_idx_q  <= 16'd2;
        sop          = 1'b1;
        replay_q     <= 1'b1;
        acc          = '0;
        an           = '0;
        eop_n        = '0;
        eop2         = '0;
        pkt          = 1'b0;
        cnum         = '0;
        state_q     <= ST_EMIT;
        emit_sop_q  <= sop;
        st_n         = ST_EMIT;
        an_n         = an;
        eopn_n       = eop_n;
        acc_q       <= acc;
        acc_n_q     <= an;
        eop_n_q     <= eop_n;
        eop2_n_q    <= eop2;
        pkt_q       <= pkt;
        cnum_q      <= cnum;
        seq_q       <= seq;
      end else begin
        // Late select: whether a live beat leaves this cycle (it hangs on
        // the retry buffer's ready and the MAC's) is known late, and the TL
        // append offset depends on it. Both outcomes are computed from
        // registers and the decision only picks one at the end.
        begin
          tx_st_t s_nt, s_t;
          s_nt = '{acc: acc, an: an, eop_n: eop_n, eop2: eop2, crc: crc, pkt: pkt,
                   sop: sop, pay: pay, seq: seq, nseq: nseq, cap_acc: cap_acc,
                   cap_n: cap_n, cap_pend: cap_pend, cap_last: cap_last,
                   cap_word: cap_word, cap_seq: cap_seq, cap_len: cap_len,
                   cseq0: cseq0, cseq1: cseq1, clen0: clen0, clen1: clen1,
                   cnum: cnum, lpend: lcrc_pend_q};
          s_nt = tx_lcrc_step(s_nt);
          s_t  = tx_live_step(s_nt, live_n_c, live_eop_c);
          begin
            logic [3:0]  nb_w;
            logic [31:0] c_cont, c_new;
            nb_w   = (tl_len_i >= 16'd8) ? 4'd8 : tl_len_i[3:0];
            c_cont = rivet_crc32_fold(crc_q, tl_word_i, nb_w);
            c_new  = rivet_crc32_fold(rivet_crc32_fold(32'hFFFF_FFFF,
                                                       {48'h0, rivet_tlp_seq_bytes(next_seq_q)}, 4'd2),
                                      tl_word_i, nb_w);
            s_nt = tx_tl_step(s_nt, tl_valid_i && tl_ready_nt, tl_len_i, tl_word_i, tl_last_i, c_cont, c_new);
            s_t  = tx_tl_step(s_t,  tl_valid_i && tl_ready_t,  tl_len_i, tl_word_i, tl_last_i, c_cont, c_new);
          end
          // The next live beat for both outcomes, so the late decision picks
          // it after the compares. ST_LIVE stands for both IDLE and LIVE: in
          // IDLE the accumulator is empty and there is no beat either way.
          begin
            live_r_t lr_nt, lr_t, nl_nt, nl_t;
            lr_nt = live_calc(ST_LIVE, s_nt.an, s_nt.eop_n, s_nt.lpend);
            lr_t  = live_calc(ST_LIVE, s_t.an,  s_t.eop_n,  s_t.lpend);
            lr_live = (live_v && beat_ready_i) ? lr_t : lr_nt;
            // Leaves out a pending LCRC: TL ready is low while there is one.
            nl_nt = live_calc(ST_LIVE, s_nt.an, s_nt.eop_n, 1'b0);
            nl_t  = live_calc(ST_LIVE, s_t.an,  s_t.eop_n,  1'b0);
            room_live = (live_v && beat_ready_i) ? room_calc(s_t.an,  nl_t.n,  s_t.pkt,  s_t.pay)
                                                 : room_calc(s_nt.an, nl_nt.n, s_nt.pkt, s_nt.pay);
            in_live = 1'b1;
          end
          if (live_v && beat_ready_i)
            s_nt = s_t;
          acc      = s_nt.acc;
          an       = s_nt.an;
          eop_n    = s_nt.eop_n;
          eop2     = s_nt.eop2;
          crc      = s_nt.crc;
          pkt      = s_nt.pkt;
          sop      = s_nt.sop;
          pay      = s_nt.pay;
          seq      = s_nt.seq;
          nseq     = s_nt.nseq;
          cap_acc  = s_nt.cap_acc;
          cap_n    = s_nt.cap_n;
          cap_pend = s_nt.cap_pend;
          cap_last = s_nt.cap_last;
          cap_word = s_nt.cap_word;
          cap_seq  = s_nt.cap_seq;
          cap_len  = s_nt.cap_len;
          cseq0    = s_nt.cseq0;
          cseq1    = s_nt.cseq1;
          clen0    = s_nt.clen0;
          clen1    = s_nt.clen1;
          cnum     = s_nt.cnum;
          lpend    = s_nt.lpend;
        end

        if ((an == 6'd0) && (eop_n == 6'd0) && !lpend) begin
          state_q <= ST_IDLE;
          st_n     = ST_IDLE;
        end else begin
          state_q <= ST_LIVE;
          st_n     = ST_LIVE;
        end
        an_n   = an;
        eopn_n = eop_n;
        lp_n   = lpend;

        acc_q      <= acc;
        acc_n_q    <= an;
        eop_n_q    <= eop_n;
        eop2_n_q   <= eop2;
        crc_q      <= crc;
        pkt_q      <= pkt;
        emit_sop_q <= sop;
        pay_q      <= pay;
        seq_q      <= seq;
        next_seq_q <= nseq;
        cap_acc_q  <= cap_acc;
        cap_n_q    <= cap_n;
        cap_pend_q <= cap_pend;
        cap_last_q <= cap_last;
        cap_word_q <= cap_word;
        cap_seq_q  <= cap_seq;
        cap_len_q  <= cap_len;
        cseq0_q    <= cseq0;
        cseq1_q    <= cseq1;
        clen0_q    <= clen0;
        clen1_q    <= clen1;
        cnum_q     <= cnum;
        lcrc_pend_q <= lpend;
      end
      lr = in_live ? lr_live : live_calc(st_n, an_n, eopn_n, lp_n);
      live_cand_q <= lr.cand;
      live_n_q    <= lr.n;
      live_eop_q  <= lr.eop;
      // ST_EMIT holds an empty accumulator and no open frame.
      {room_t_q, room_nt_q} <= in_live ? room_live : room_calc(6'd0, 4'd0, 1'b0, pay_q);
      if (clear_i)
        next_seq_q <= '0;
    end
  end

`ifndef SYNTHESIS
  // The registered live beat matches the one computed from the registers.
  always @(posedge clk_i)
    if (rst_ni) begin
      live_r_t ref_lr;
      ref_lr = live_calc(state_q, acc_n_q, eop_n_q, lcrc_pend_q);
      if ({live_cand_q, live_n_q, live_eop_q} !== {ref_lr.cand, ref_lr.n, ref_lr.eop})
        $error("rivet_dll_tlp_tx: live beat %0b/%0d/%0b != %0b/%0d/%0b from the registers",
               live_cand_q, live_n_q, live_eop_q, ref_lr.cand, ref_lr.n, ref_lr.eop);
      if (!lcrc_pend_q && ({room_t_q, room_nt_q} !== room_calc(acc_n_q, live_n_q, pkt_q, pay_q)))
        $error("rivet_dll_tlp_tx: room %0b/%0b != %0b from the registers",
               room_t_q, room_nt_q, room_calc(acc_n_q, live_n_q, pkt_q, pay_q));
    end

  // The MAC frames a TLP from its first beat to its last with no idle
  // cycle between them: once a frame has started, a beat must be offered
  // every cycle until its last one is taken. A link that leaves L0
  // (enable_i low, or clear_i) abandons the frame, so that is no gap.
  logic in_frame_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      in_frame_q <= 1'b0;
    end else begin
      if (!enable_i || clear_i)
        in_frame_q <= 1'b0;
      else begin
        if (in_frame_q && !beat_valid_o)
          $error("rivet_dll_tlp_tx: no beat offered inside a TLP frame");
        if (beat_valid_o && beat_ready_i)
          in_frame_q <= !beat_o.eop;
      end
    end
  end
`endif

endmodule : rivet_dll_tlp_tx

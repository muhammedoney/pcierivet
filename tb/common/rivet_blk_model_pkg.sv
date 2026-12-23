// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// 128b/130b blocks of one lane as PCIe Base 4.0, 4.2.2 to 4.2.7 defines them,
// written from the standard and not from the RTL (no rivet_pkg here).
//
//   rivet_blk_enc  plain symbols -> symbols on the lane
//   rivet_blk_dec  symbols on the lane -> plain symbols, checks every rule
//   rivet_blk_pace the PHY's transmit side: when it takes a word
//
// The first two work one symbol at a time. The checkers keep their findings in errs.

package rivet_blk_model_pkg;

  localparam logic [1:0] HDR_OS   = 2'b01;
  localparam logic [1:0] HDR_DATA = 2'b10;

  typedef enum int {
    BLK_NONE, BLK_DATA, BLK_TS1, BLK_TS2, BLK_SKP, BLK_EIEOS, BLK_SDS, BLK_EIOS, BLK_FTS, BLK_BAD
  } blk_kind_e;

  // Scrambler seed of a lane (4.2.2.4), by Lane Number.
  function automatic logic [22:0] blk_seed(input int lane);
    case (lane % 8)
      0:       return 23'h1DBFBC;
      1:       return 23'h0607BB;
      2:       return 23'h1EC760;
      3:       return 23'h18C0DB;
      4:       return 23'h010F12;
      5:       return 23'h19CFC9;
      6:       return 23'h0277CE;
      default: return 23'h1BB807;
    endcase
  endfunction

  // X^23 + X^21 + X^16 + X^8 + X^5 + X^2 + 1, one bit per call, as drawn in
  // the standard: the output is D22, which feeds the taps.
  function automatic logic [22:0] blk_lfsr_bit(input logic [22:0] d);
    logic [22:0] n;
    n     = {d[21:0], d[22]};
    n[2]  = d[1]  ^ d[22];
    n[5]  = d[4]  ^ d[22];
    n[8]  = d[7]  ^ d[22];
    n[16] = d[15] ^ d[22];
    n[21] = d[20] ^ d[22];
    return n;
  endfunction

  // Fixed symbols of an ordered set. SKP symbols 13 to 15 are not fixed.
  function automatic logic [7:0] blk_os_sym(input blk_kind_e kind, input int i, input bit gen4);
    static logic [7:0] fts [16] = '{8'h55, 8'h47, 8'h4E, 8'hC7, 8'hCC, 8'hC6, 8'hC9, 8'h25,
                                    8'h6E, 8'hEC, 8'h88, 8'h7F, 8'h80, 8'h8D, 8'h8B, 8'h8E};
    case (kind)
      BLK_EIEOS: return (gen4 ? ((i / 2) % 2 == 1) : (i % 2 == 1)) ? 8'hFF : 8'h00;
      BLK_SDS:   return (i == 0) ? 8'hE1 : 8'h55;
      BLK_EIOS:  return 8'h66;
      BLK_FTS:   return fts[i];
      BLK_SKP:   return (i < 12) ? 8'hAA : 8'hE1;
      BLK_TS1:   return (i == 0) ? 8'h1E : 8'h4A;
      BLK_TS2:   return (i == 0) ? 8'h2D : 8'h45;
      default:   return 8'h00;
    endcase
  endfunction

  function automatic int blk_disp(input logic [7:0] s);
    return 2 * $countones(s) - 8;
  endfunction

  function automatic int blk_sat(input int v);
    return (v > 511) ? 511 : ((v < -511) ? -511 : v);
  endfunction

  // Scrambler, data parity and DC balance: the same on both ends.
  class rivet_blk_lane;
    int          lane;
    logic [22:0] lfsr;
    int          dc;          // ones minus zeros of the TS sets sent
    bit          parity;      // of the data blocks since the last SDS or SKP
    bit          prev_data;   // the block before this one was data

    function new(int lane_n);
      lane = lane_n;
      restart();
    endfunction

    virtual function void restart();
      lfsr      = blk_seed(lane);
      dc        = 0;
      parity    = 1'b0;
      prev_data = 1'b0;
    endfunction

    function logic [7:0] pad();
      logic [7:0] p;
      for (int b = 0; b < 8; b++) begin
        p[b] = lfsr[22];
        lfsr = blk_lfsr_bit(lfsr);
      end
      return p;
    endfunction

    // SKP symbols 13 to 15: parity or its stand-in, then the LFSR.
    function logic [7:0] skp_sym(int i);
      if (i == 13) return {prev_data ? parity : ~lfsr[22], lfsr[22:16]};
      return (i == 14) ? lfsr[15:8] : lfsr[7:0];
    endfunction

    // Lane symbol 14 or 15 of a TS. dc holds the count to the end of symbol 11.
    function logic [7:0] ts_tail(int i, int dc11, logic [7:0] scr);
      if (dc11 > 31)  return (i == 14) ? 8'h20 : 8'h08;
      if (dc11 < -31) return (i == 14) ? 8'hDF : 8'hF7;
      if ((i == 15) && (dc11 > 15))  return 8'h08;
      if ((i == 15) && (dc11 < -15)) return 8'hF7;
      return scr;
    endfunction
  endclass

  class rivet_blk_enc extends rivet_blk_lane;
    int dc11;

    function new(int lane_n);
      super.new(lane_n);
    endfunction

    // plain is used for data and for TS symbols 1 to 9.
    function logic [7:0] sym(blk_kind_e kind, int i, logic [7:0] plain, bit gen4);
      logic [7:0] p, w;
      if (kind == BLK_SKP) begin
        w = (i < 13) ? blk_os_sym(BLK_SKP, i, gen4) : skp_sym(i);
        if (i == 15) begin parity = 1'b0; prev_data = 1'b0; end
        return w;
      end
      p = pad();
      case (kind)
        BLK_DATA: begin
          w         = plain ^ p;
          parity   ^= ^w;
          prev_data = 1'b1;
          return w;
        end
        BLK_TS1, BLK_TS2: begin
          w = ((i >= 1) && (i <= 9)) ? plain : blk_os_sym(kind, i, gen4);
          if (i != 0) w = w ^ p;
          if (i == 12) dc11 = dc;
          if (i >= 14) w = ts_tail(i, dc11, w);
          dc = blk_sat(dc + blk_disp(w));
        end
        default: begin
          w = blk_os_sym(kind, i, gen4);
          if (kind == BLK_SDS) parity = 1'b0;
          if (kind == BLK_EIEOS) begin
            if ((i == 0) && prev_data) dc = 0;
            if (i == 15) lfsr = blk_seed(lane);
          end
        end
      endcase
      prev_data = 1'b0;
      return w;
    endfunction
  endclass

  class rivet_blk_dec extends rivet_blk_lane;
    string     errs [$];
    blk_kind_e kind;          // of the block in progress
    int        idx;           // its next symbol, 16 when complete
    bit        locked;        // an EIEOS has set the LFSR
    bit        in_ds;         // in a data stream
    bit        eds;           // set by the user of the class: the block ended in EDS
    int        ts_run;        // TS sets since the last EIEOS
    int        since_skp;     // blocks since the last SKP
    int        dc11;
    int        n_blk [10];    // blocks seen, by kind
    int        gap_max, gap_min;

    function new(int lane_n);
      super.new(lane_n);
      gap_min = 1_000_000;
    endfunction

    virtual function void restart();
      super.restart();
      kind = BLK_NONE; idx = 16; locked = 1'b0; in_ds = 1'b0; eds = 1'b0;
      ts_run = 0; since_skp = 0;
    endfunction

    function void err(string s);
      if (errs.size() < 20) errs.push_back($sformatf("lane %0d, %s symbol %0d: %s", lane, kind.name(), idx, s));
    endfunction

    function void open_block(logic [1:0] hdr, logic [7:0] raw);
      blk_kind_e last;
      last = kind;
      if (idx != 16) err("block start before the last block ended");
      idx = 0;
      if (hdr == HDR_DATA) kind = BLK_DATA;
      else if (hdr != HDR_OS) begin kind = BLK_BAD; err($sformatf("sync header %02b", hdr)); end
      else case (raw)
        8'h1E:   kind = BLK_TS1;
        8'h2D:   kind = BLK_TS2;
        8'hAA:   kind = BLK_SKP;
        8'h00:   kind = BLK_EIEOS;
        8'hE1:   kind = BLK_SDS;
        8'h66:   kind = BLK_EIOS;
        8'h55:   kind = BLK_FTS;
        default: begin kind = BLK_BAD; err($sformatf("unknown ordered set %02h", raw)); end
      endcase
      if (!locked && (kind != BLK_EIEOS)) err("not an EIEOS after Electrical Idle");
      if ((kind == BLK_DATA) && !in_ds) err("data without SDS");
      if (last == BLK_DATA) begin
        if ((kind == BLK_DATA) && eds)  err("data after EDS");
        if ((kind != BLK_DATA) && !eds) err("ordered set without EDS before it");
        if (!(kind inside {BLK_DATA, BLK_SKP, BLK_EIEOS, BLK_EIOS})) err("may not follow the data stream");
      end
      if (kind inside {BLK_TS1, BLK_TS2}) begin
        if (ts_run >= 32) err("no EIEOS after 32 TS sets");
        ts_run++;
      end
      if (kind == BLK_EIEOS) ts_run = 0;
      if (kind == BLK_SDS) in_ds = 1'b1;
      if (kind inside {BLK_TS1, BLK_TS2, BLK_EIEOS, BLK_EIOS, BLK_FTS, BLK_BAD}) in_ds = 1'b0;
      if (kind == BLK_SKP) begin
        if (n_blk[BLK_SKP] != 0 && since_skp > gap_max) gap_max = since_skp;
        if (n_blk[BLK_SKP] != 0 && since_skp < gap_min) gap_min = since_skp;
        since_skp = 0;
      end
      since_skp++;
      n_blk[kind]++;
      eds = 1'b0;
    endfunction

    function logic [7:0] sym(bit start, logic [1:0] hdr, logic [7:0] raw, bit gen4);
      logic [7:0] p, w, want;
      if (start) open_block(hdr, raw);
      else if (idx >= 16) begin
        err("symbols past the end of the block");
        return raw;
      end
      if (kind == BLK_SKP) begin
        want = (idx < 13) ? blk_os_sym(BLK_SKP, idx, gen4) : skp_sym(idx);
        if (raw !== want) err($sformatf("%02h, expected %02h", raw, want));
        if (idx == 15) begin parity = 1'b0; prev_data = 1'b0; end
        idx++;
        return raw;
      end
      p = pad();
      w = raw;
      case (kind)
        BLK_DATA: begin
          w         = raw ^ p;
          parity   ^= ^raw;
          prev_data = 1'b1;
        end
        BLK_TS1, BLK_TS2: begin
          if (idx != 0) w = raw ^ p;
          if (idx == 12) dc11 = dc;
          if (idx >= 14) begin
            want = ts_tail(idx, dc11, blk_os_sym(kind, idx, gen4) ^ p);
            if (raw !== want) err($sformatf("%02h, expected %02h, DC balance %0d", raw, want, dc11));
          end else if (((idx >= 10) || ((kind == BLK_TS2) && (idx >= 7))) &&
                       (w !== blk_os_sym(kind, idx, gen4)))
            err($sformatf("%02h, expected the TS identifier", w));
          dc        = blk_sat(dc + blk_disp(raw));
          prev_data = 1'b0;
        end
        default: begin
          if ((kind != BLK_BAD) && (raw !== blk_os_sym(kind, idx, gen4)))
            err($sformatf("%02h, expected %02h", raw, blk_os_sym(kind, idx, gen4)));
          if (kind == BLK_SDS) parity = 1'b0;
          if (kind == BLK_EIEOS) begin
            if ((idx == 0) && prev_data) dc = 0;
            if (idx == 15) begin lfsr = blk_seed(lane); locked = 1'b1; end
          end
          prev_data = 1'b0;
        end
      endcase
      idx++;
      return w;
    endfunction
  endclass

  // A block has 130 bits on the lane and 128 on the PIPE. The PHY makes up the
  // two bits by not taking a word once per 64 words, which is 16 blocks at
  // 8.0 GT/s and 32 blocks at 16.0 GT/s. It counts from the first word after
  // Electrical Idle. The MAC must hold TxDataValid low in exactly that cycle.
  class rivet_blk_pace;
    string errs [$];
    int    slot;       // words taken since the last pause
    int    gap;        // cycles in which the PHY found no word
    int    n_pause;

    function new();
      restart();
    endfunction

    // Lanes in Electrical Idle.
    function void restart();
      slot = 0;
      gap  = 0;
    endfunction

    // Call once per PCLK outside Electrical Idle. Returns 1 when the PHY takes
    // the word. The words may end before Electrical Idle, so a gap is an error
    // only when more words follow it.
    function bit cycle(bit valid);
      if (slot == 64) begin
        slot = 0;
        if (valid) errs.push_back("TxDataValid high in the PHY's pause, the word is lost");
        else if (gap == 0) n_pause++;
        return 1'b0;
      end
      slot++;
      if (!valid) begin
        gap++;
        return 1'b0;
      end
      if (gap != 0) errs.push_back($sformatf("TxDataValid low for %0d cycles in which the PHY takes a word", gap));
      gap = 0;
      return 1'b1;
    endfunction
  endclass

endpackage : rivet_blk_model_pkg

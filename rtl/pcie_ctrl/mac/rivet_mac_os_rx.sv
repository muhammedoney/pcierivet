// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// MAC ordered-set / TS receiver (Gen2, 8b/10b symbol plane).
//
// Every LTSSM exit out of Polling and Configuration is phrased as "N consecutive
// ordered sets of a given shape", so this block does the counting and hands the
// LTSSM booleans plus the captured TS fields. Detection is a sliding symbol
// window: with two symbols per pclk a TS can complete on either symbol phase,
// so both alignments are compared each cycle.
//
// 8b/10b packet framing uses a registered symbol pre-decoder feeding a
// byte-packing gearbox so 250 MHz timing closes without a 160-byte
// byte-address mux. At 8 and 16 GT/s rivet_mac_rx_blk does the framing.

module rivet_mac_os_rx #(
  parameter int unsigned LANES           = 1,
  parameter int unsigned PIPE_DATA_WIDTH = 16
) (
  input  logic pclk_i,
  input  logic rst_ni,
  input  logic [2:0] rate_i = rivet_pkg::RIVET_PIPE_RATE_GEN2,

  input  logic [PIPE_DATA_WIDTH*LANES-1:0] sym_data_i,
  input  logic [2*LANES-1:0]               sym_datak_i,
  input  logic [LANES-1:0]                 sym_valid_i,
  input  logic [LANES-1:0]                 os_block_i = '0,
  input  logic [LANES-1:0]                 block_start_i = '0,
  input  logic [3*LANES-1:0]               rxstatus_i,

  input  logic [LANES-1:0]                 lane_en_i,
  input  logic                             capture_clr_i, // LTSSM state entry

  // Consecutive-reception flags ("all"/"any" over enabled lanes)
  output logic ts1_pad_all_o,   // TS1, Link and Lane = PAD
  output logic ts1_pad_any_o,
  output logic ts2_pad_all_o,   // TS2, Link and Lane = PAD
  output logic ts2_pad_any_o,
  output logic ts1_link_all_o,  // TS1, Link non-PAD, Lane = PAD
  output logic ts1_link_any_o,
  output logic ts1_lane_all_o,  // TS1, Link and Lane non-PAD
  output logic ts1_lane_any_o,
  output logic ts2_cfg_all_o,   // TS2, Link and Lane non-PAD
  output logic ts_lock_all_o,   // every lane: 8 consecutive TS1 or TS2 with numbers (4.2.6.4.1)
  output logic ts2_cfg_any_o,
  output logic idle_all_o,      // 8 consecutive Idle Symbol Times (all/any lanes)
  output logic idle_any_o,
  // Combinational: any enabled Lane saw descrambled 00h D this cycle (Base:
  // "16 Idle Symbols sent after receiving one" — one Symbol, not eight).
  output logic idle_sym_any_o,
  output logic ts_rx_any_o,     // one whole TS1 or TS2 on an enabled lane this cycle

  // Per-lane TS shape (threshold met). Used to narrow lane_en when the partner
  // configures fewer Lanes than our port width (docs/mac.md §7.1).
  output logic [LANES-1:0] ts1_link_lanes_o,
  output logic [LANES-1:0] ts1_lane_lanes_o,

  // Captured TS fields (sticky until capture_clr_i)
  output logic [7:0]         rx_link_num_o,
  output logic [8*LANES-1:0] rx_lane_num_o,
  output logic [7:0]         rx_n_fts_o,
  output logic [7:0]         rx_rate_id_o,
  output logic [7:0]         rx_train_ctrl_o,
  // 8.0 and 16.0 GT/s, one pulse per Lane and TS: a valid TS1 with its Symbols
  // 6 to 9 (Symbol 6 lowest), or any other TS.
  output logic [LANES-1:0]    rx_ts1_eq_vld_o,
  output logic [LANES-1:0]    rx_ts1_eq_break_o,
  output logic [32*LANES-1:0] rx_ts1_eq_o,
  // Transmitter Preset of the last EQ TS2 at 2.5 or 5.0 GT/s, per lane. Not
  // valid once a standard TS2 follows. capture_clr_i keeps it.
  output logic [LANES-1:0]   rx_eq_preset_vld_o,
  output logic [4*LANES-1:0] rx_eq_preset_o,
  output logic               rx_lane_num_changed_o,

  output logic [LANES-1:0]   polarity_inverted_o,
  output logic               deskew_done_o,
  output logic               rx_err_o,

  // Toward DLL
  output rivet_pkg::rivet_dll_mac_rx_beat_t dll_rx_beat_o,
  output logic                              dll_rx_valid_o,
  input  logic                              dll_rx_ready_i
);

  import rivet_pkg::*;

  localparam int unsigned SYMS = PIPE_DATA_WIDTH / 8;
  localparam int unsigned WIN  = RIVET_TS_LEN + SYMS - 1;
  localparam int unsigned NSYM = SYMS * LANES;

  localparam logic [3:0] TH_TS     = 4'(RIVET_N_TS_CONSEC);
  localparam logic [3:0] TH_NUM    = 4'(RIVET_N_TS_NUM_CONSEC);
  localparam logic [3:0] TH_IDLE   = 4'(RIVET_N_IDLE_CONSEC);
  localparam logic [3:0] CNT_MAX   = 4'hF;
  localparam logic [3:0] IDLE_STEP = 4'(SYMS); // Idle counts Symbol Times

`ifndef SYNTHESIS
  initial begin
    // 32 elaborates for Gen3. 64 elaborates for Gen4. The 64-bit block
    // pipe is a later slice.
    if (!(PIPE_DATA_WIDTH == 16 || PIPE_DATA_WIDTH == 32 ||
          PIPE_DATA_WIDTH == 64))
      $error("rivet_mac_os_rx: PIPE_DATA_WIDTH must be 16, 32, or 64 (got %0d)",
             PIPE_DATA_WIDTH);
    if (!rivet_lanes_legal(LANES))
      $error("rivet_mac_os_rx LANES must be 1, 2, or 4");
  end
`endif

  // Symbol window per lane: {valid, is_k, symbol}; index 0 is the newest symbol.
  logic [9:0] win_q [LANES][WIN];
  // First 12 bytes of a Gen3 ordered-set block. The last word is parsed live.
  logic [7:0] blk_q [LANES][12];
  logic [4:0] blk_n_q [LANES];

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int unsigned l = 0; l < LANES; l++) begin
        blk_n_q[l] <= '0;
        for (int unsigned j = 0; j < 12; j++) blk_q[l][j] <= '0;
      end
    end else if (!rivet_pkg::rivet_pipe_block_rate(rate_i)) begin
      for (int unsigned l = 0; l < LANES; l++) blk_n_q[l] <= '0;
    end else if (rate_i == RIVET_PIPE_RATE_GEN4) begin
      // Two 8-byte words. Bytes 0–7 are stored on the start word and parsed
      // when the second word arrives.
      for (int unsigned l = 0; l < LANES; l++) begin
        if (sym_valid_i[l] && os_block_i[l] && block_start_i[l]) begin
          for (int unsigned s = 0; s < 8; s++) begin
            if (s < SYMS)
              blk_q[l][s] <= sym_data_i[PIPE_DATA_WIDTH*l + 8*s +: 8];
          end
          blk_n_q[l] <= 5'd8;
        end else if (sym_valid_i[l] && os_block_i[l] && (blk_n_q[l] == 5'd8)) begin
          blk_n_q[l] <= '0;
        end
      end
    end else begin
      for (int unsigned l = 0; l < LANES; l++) begin
        if (sym_valid_i[l] && os_block_i[l] && block_start_i[l]) begin
          for (int unsigned s = 0; s < 4; s++) begin
            if (s < SYMS)
              blk_q[l][s] <= sym_data_i[PIPE_DATA_WIDTH*l + 8*s +: 8];
          end
          blk_n_q[l] <= 5'd4;
        end else if (sym_valid_i[l] && os_block_i[l] && (blk_n_q[l] < 5'd12)) begin
          for (int unsigned s = 0; s < 4; s++) begin
            if ((s < SYMS) && ((blk_n_q[l] + 5'(s)) < 5'd12))
              blk_q[l][blk_n_q[l] + s] <= sym_data_i[PIPE_DATA_WIDTH*l + 8*s +: 8];
          end
          blk_n_q[l] <= blk_n_q[l] + 5'd4;
        end else if (sym_valid_i[l] && os_block_i[l] && (blk_n_q[l] == 5'd12)) begin
          blk_n_q[l] <= '0;
        end
      end
    end
  end

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int unsigned l = 0; l < LANES; l++) begin
        for (int unsigned i = 0; i < WIN; i++) win_q[l][i] <= '0;
      end
    end else begin
      for (int unsigned l = 0; l < LANES; l++) begin
        // Gen1/Gen2 on a wide pipe: shift two symbols from the low 16 bits.
        if ((PIPE_DATA_WIDTH > 16) && !rivet_pkg::rivet_pipe_block_rate(rate_i)) begin
          for (int unsigned i = WIN - 1; i >= 2; i--) win_q[l][i] <= win_q[l][i-2];
          for (int unsigned s = 0; s < 2; s++) begin
            win_q[l][1-s] <= {sym_valid_i[l],
                              sym_datak_i[2*l + s],
                              sym_data_i[PIPE_DATA_WIDTH*l + 8*s +: 8]};
          end
        end else begin
          for (int unsigned i = WIN - 1; i >= SYMS; i--) win_q[l][i] <= win_q[l][i-SYMS];
          for (int unsigned s = 0; s < SYMS; s++) begin
            win_q[l][SYMS-1-s] <= {sym_valid_i[l],
                                   (s < 2) ? sym_datak_i[2*l + s] : 1'b0,
                                   sym_data_i[PIPE_DATA_WIDTH*l + 8*s +: 8]};
          end
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // TS classification
  // ---------------------------------------------------------------------------
  logic [LANES-1:0] det_ts1_pad;
  logic [LANES-1:0] det_ts2_pad;
  logic [LANES-1:0] det_ts1_link;
  logic [LANES-1:0] det_ts1_lane;
  logic [LANES-1:0] det_ts2_cfg;
  logic [LANES-1:0] det_any_ts;
  logic [LANES-1:0] det_ts_cut;    // a TS cut short: COM again at its symbol 15
  logic [LANES-1:0] det_inverted;
  logic [LANES-1:0] det_idle;
  logic [LANES-1:0] det_k;

  logic [7:0]       dcap_link_num [LANES];
  logic [7:0]       dcap_lane_num [LANES];
  logic [7:0]       dcap_n_fts    [LANES];
  logic [7:0]       dcap_rate_id  [LANES];
  logic [7:0]       dcap_train    [LANES];
  logic [31:0]      dcap_eq       [LANES];   // TS1 symbols 6 to 9
  logic [LANES-1:0] det_ts1_blk;
  logic [LANES-1:0] det_eq;                 // EQ TS1 or EQ TS2 at 8b/10b
  logic [3:0]       dcap_preset   [LANES];

  // Symbols 10 to 13 of a block, low byte first: the identifier in both TSs
  // (4.2.4.1). Symbols 14 and 15 may hold DC balance values instead.
  logic [31:0] blk_id [LANES];
  logic [15:0] blk_89 [LANES];   // Symbols 8 and 9: still on the bus at 16.0 GT/s
  for (genvar l = 0; l < LANES; l++) begin : g_blk_id
    wire [31:0] id_g3 = {sym_data_i[PIPE_DATA_WIDTH*l +: 16], blk_q[l][11], blk_q[l][10]};
    if (PIPE_DATA_WIDTH == 64) begin : g_64
      assign blk_id[l] = (rate_i == RIVET_PIPE_RATE_GEN4)
          ? sym_data_i[PIPE_DATA_WIDTH*l + 16 +: 32] : id_g3;
      assign blk_89[l] = (rate_i == RIVET_PIPE_RATE_GEN4)
          ? sym_data_i[PIPE_DATA_WIDTH*l +: 16] : {blk_q[l][9], blk_q[l][8]};
    end else begin : g_32
      assign blk_id[l] = id_g3;
      assign blk_89[l] = {blk_q[l][9], blk_q[l][8]};
    end
  end

  function automatic logic ts_blk_id(input logic [7:0] s0, input logic [31:0] id);
    return ((s0 == RIVET_SYM_TS1_BLK) && (id == {4{RIVET_SYM_TS1_ID}})) ||
           ((s0 == RIVET_SYM_TS2_BLK) && (id == {4{RIVET_SYM_TS2_ID}}));
  endfunction

  always_comb begin
    det_ts1_pad  = '0;
    det_ts2_pad  = '0;
    det_ts1_link = '0;
    det_ts1_lane = '0;
    det_ts2_cfg  = '0;
    det_any_ts   = '0;
    det_ts_cut   = '0;
    det_ts1_blk  = '0;
    det_inverted = '0;
    det_idle     = '0;
    det_k        = '0;

    for (int unsigned l = 0; l < LANES; l++) begin
      dcap_link_num[l] = '0;
      dcap_lane_num[l] = '0;
      dcap_n_fts[l]    = '0;
      dcap_rate_id[l]  = '0;
      dcap_train[l]    = '0;
      dcap_eq[l]       = '0;
      det_eq[l]        = 1'b0;
      dcap_preset[l]   = '0;

      if (rivet_pkg::rivet_pipe_block_rate(rate_i) && sym_valid_i[l] && os_block_i[l] &&
          !block_start_i[l] &&
          (((rate_i == RIVET_PIPE_RATE_GEN3) && (blk_n_q[l] == 5'd12)) ||
           ((rate_i == RIVET_PIPE_RATE_GEN4) && (blk_n_q[l] == 5'd8))) &&
          ts_blk_id(blk_q[l][0], blk_id[l])) begin
        // Equalization fields are in the TS1 only. A TS1 with a wrong parity
        // bit is not valid (4.2.4.1) and ends the run.
        if (blk_q[l][0] == RIVET_SYM_TS1_BLK) begin
          dcap_eq[l]     = {blk_89[l], blk_q[l][7], blk_q[l][6]};
          det_ts1_blk[l] = !(^dcap_eq[l]);
        end
        det_any_ts[l]    = (blk_q[l][0] != RIVET_SYM_TS1_BLK) || det_ts1_blk[l];
        det_ts_cut[l]    = !det_any_ts[l];
        dcap_link_num[l] = blk_q[l][1];
        dcap_lane_num[l] = blk_q[l][2];
        dcap_n_fts[l]    = blk_q[l][3];
        dcap_rate_id[l]  = blk_q[l][4];
        dcap_train[l]    = blk_q[l][5];
        if (!det_any_ts[l]) begin
          // Nothing to count
        end else if (blk_q[l][0] == RIVET_SYM_TS1_BLK) begin
          if ((blk_q[l][1] == RIVET_SYM_PAD) && (blk_q[l][2] == RIVET_SYM_PAD))
            det_ts1_pad[l] = 1'b1;
          else if ((blk_q[l][1] != RIVET_SYM_PAD) && (blk_q[l][2] == RIVET_SYM_PAD))
            det_ts1_link[l] = 1'b1;
          else if ((blk_q[l][1] != RIVET_SYM_PAD) && (blk_q[l][2] != RIVET_SYM_PAD))
            // For Recovery.RcvrLock: the partner is out of equalization too.
            det_ts1_lane[l] = (blk_q[l][6][1:0] == 2'b00);
        end else if ((blk_q[l][1] == RIVET_SYM_PAD) && (blk_q[l][2] == RIVET_SYM_PAD)) begin
          det_ts2_pad[l] = 1'b1;
        end else if ((blk_q[l][1] != RIVET_SYM_PAD) && (blk_q[l][2] != RIVET_SYM_PAD)) begin
          det_ts2_cfg[l] = 1'b1;
        end
      end

      // A data block is logical idle for Recovery.Idle.
      if (rivet_pkg::rivet_pipe_block_rate(rate_i) && sym_valid_i[l] && !os_block_i[l])
        det_idle[l] = 1'b1;

      // Idle / K activity on the newest symbols of this lane.
      for (int unsigned s = 0; s < SYMS; s++) begin
        if (rivet_pkg::rivet_pipe_block_rate(rate_i) || (s >= 2))
          continue;
        if (sym_valid_i[l]) begin
          if ((s < 2) && sym_datak_i[2*l + s]) det_k[l] = 1'b1;
          else if (sym_data_i[PIPE_DATA_WIDTH*l + 8*s +: 8] == 8'h00)
            det_idle[l] = 1'b1;
        end
      end

      for (int unsigned a = 0; a < SYMS; a++) begin
        logic all_valid;
        logic id_ts1, id_ts2, id_ts1_inv, id_ts2_inv;
        logic com_ok, link_pad, lane_pad;
        logic is_ts1, is_ts2;
        logic id_cut;
        logic [8:0] sym6;
        logic sym6_eq;

        all_valid  = 1'b1;
        id_ts1     = 1'b1;
        id_ts2     = 1'b1;
        id_ts1_inv = 1'b1;
        id_ts2_inv = 1'b1;
        is_ts1     = 1'b0;
        id_cut     = 1'b1;
        is_ts2     = 1'b0;
        if (a >= rivet_pkg::rivet_pipe_nsym(rate_i))
          continue;

        for (int unsigned j = 0; j < RIVET_TS_LEN; j++) begin
          if (!win_q[l][a + RIVET_TS_LEN - 1 - j][9]) all_valid = 1'b0;
        end

        com_ok   = win_q[l][a + 15][8] && (win_q[l][a + 15][7:0] == RIVET_SYM_COM);
        link_pad = win_q[l][a + 14][8] && (win_q[l][a + 14][7:0] == RIVET_SYM_PAD);
        lane_pad = win_q[l][a + 13][8] && (win_q[l][a + 13][7:0] == RIVET_SYM_PAD);

        // Symbols 6..15 carry the TS identifier (or its complement). Symbol 6 of
        // an EQ TS1 or EQ TS2 holds {1, preset[3:0], hint[2:0]} instead.
        sym6    = win_q[l][a + RIVET_TS_LEN - 1 - 6][8:0];
        sym6_eq = !sym6[8] && sym6[7];
        if (sym6 != {1'b0, RIVET_SYM_TS1_ID_INV})             id_ts1_inv = 1'b0;
        if (sym6 != {1'b0, RIVET_SYM_TS2_ID_INV})             id_ts2_inv = 1'b0;
        if ((sym6 != {1'b0, RIVET_SYM_TS1_ID}) && !sym6_eq)   id_ts1     = 1'b0;
        if ((sym6 != {1'b0, RIVET_SYM_TS2_ID}) && !sym6_eq)   id_ts2     = 1'b0;
        for (int unsigned j = 7; j < RIVET_TS_LEN; j++) begin
          if (win_q[l][a + RIVET_TS_LEN - 1 - j][8]) begin
            id_ts1     = 1'b0;
            id_ts2     = 1'b0;
            id_ts1_inv = 1'b0;
            id_ts2_inv = 1'b0;
          end else begin
            if (win_q[l][a + RIVET_TS_LEN - 1 - j][7:0] != RIVET_SYM_TS1_ID)     id_ts1     = 1'b0;
            if (win_q[l][a + RIVET_TS_LEN - 1 - j][7:0] != RIVET_SYM_TS2_ID)     id_ts2     = 1'b0;
            if (win_q[l][a + RIVET_TS_LEN - 1 - j][7:0] != RIVET_SYM_TS1_ID_INV) id_ts1_inv = 1'b0;
            if (win_q[l][a + RIVET_TS_LEN - 1 - j][7:0] != RIVET_SYM_TS2_ID_INV) id_ts2_inv = 1'b0;
          end
        end

        // Symbols 6..14 a TS identifier and symbol 15 a K symbol: the TS was
        // cut short (15 symbols) by the next ordered set. It is no TS, and it
        // ends the run of consecutive TSs (4.2.4.1).
        id_cut = (sym6 == {1'b0, RIVET_SYM_TS1_ID}) || (sym6 == {1'b0, RIVET_SYM_TS2_ID}) || sym6_eq;
        for (int unsigned j = 7; j < RIVET_TS_LEN - 1; j++) begin
          if (win_q[l][a + RIVET_TS_LEN - 1 - j][8] ||
              ((win_q[l][a + RIVET_TS_LEN - 1 - j][7:0] != RIVET_SYM_TS1_ID) &&
               (win_q[l][a + RIVET_TS_LEN - 1 - j][7:0] != RIVET_SYM_TS2_ID) &&
               (win_q[l][a + RIVET_TS_LEN - 1 - j][7:0] != RIVET_SYM_TS1_ID_INV) &&
               (win_q[l][a + RIVET_TS_LEN - 1 - j][7:0] != RIVET_SYM_TS2_ID_INV)))
            id_cut = 1'b0;
        end
        if (!rivet_pkg::rivet_pipe_block_rate(rate_i) && all_valid && com_ok && id_cut &&
            win_q[l][a][8])
          det_ts_cut[l] = 1'b1;

        if (!rivet_pkg::rivet_pipe_block_rate(rate_i) && all_valid && com_ok) begin
          is_ts1 = id_ts1 || id_ts1_inv;
          is_ts2 = id_ts2 || id_ts2_inv;

          if (is_ts1 || is_ts2) begin
            det_any_ts[l]   = 1'b1;
            dcap_link_num[l] = win_q[l][a + 14][7:0];
            dcap_lane_num[l] = win_q[l][a + 13][7:0];
            dcap_n_fts[l]    = win_q[l][a + 12][7:0];
            dcap_rate_id[l]  = win_q[l][a + 11][7:0];
            dcap_train[l]    = win_q[l][a + 10][7:0];
            if (id_ts1_inv || id_ts2_inv) det_inverted[l] = 1'b1;
            det_eq[l]        = sym6_eq && !id_ts1_inv && !id_ts2_inv;
            dcap_preset[l]   = sym6[6:3];

            if (is_ts1) begin
              if (link_pad && lane_pad)        det_ts1_pad[l]  = 1'b1;
              else if (!link_pad && lane_pad)  det_ts1_link[l] = 1'b1;
              else if (!link_pad && !lane_pad) det_ts1_lane[l] = 1'b1;
            end else begin
              if (link_pad && lane_pad)        det_ts2_pad[l]  = 1'b1;
              else if (!link_pad && !lane_pad) det_ts2_cfg[l]  = 1'b1;
            end
          end
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Detection stage: one register between TS detection and everything that
  // counts or captures it. The window compare and the per-lane counter
  // enables do not fit one 4 ns PCLK together. A hit seen in the cycle of
  // capture_clr_i is dropped here, as the clear wins over it unstaged.
  // ---------------------------------------------------------------------------
  logic [LANES-1:0] hit_ts1_pad, hit_ts2_pad, hit_ts1_link, hit_ts1_lane, hit_ts2_cfg;
  logic [LANES-1:0] hit_any_ts, hit_ts_cut, hit_inverted, hit_idle, hit_k;
  logic [LANES-1:0] sym_valid_q;
  logic [7:0]       cap_link_num [LANES];
  logic [7:0]       cap_lane_num [LANES];
  logic [7:0]       cap_n_fts    [LANES];
  logic [7:0]       cap_rate_id  [LANES];
  logic [7:0]       cap_train    [LANES];
  logic [LANES-1:0] hit_ts1_blk;
  logic [31:0]      cap_eq       [LANES];
  logic [LANES-1:0] hit_eq;
  logic [3:0]       cap_preset   [LANES];

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      hit_ts1_pad  <= '0;
      hit_ts2_pad  <= '0;
      hit_ts1_link <= '0;
      hit_ts1_lane <= '0;
      hit_ts2_cfg  <= '0;
      hit_any_ts   <= '0;
      hit_ts_cut   <= '0;
      hit_ts1_blk  <= '0;
      hit_inverted <= '0;
      hit_eq       <= '0;
      hit_idle     <= '0;
      hit_k        <= '0;
      sym_valid_q  <= '0;
      for (int unsigned l = 0; l < LANES; l++) begin
        cap_link_num[l] <= '0;
        cap_lane_num[l] <= '0;
        cap_n_fts[l]    <= '0;
        cap_rate_id[l]  <= '0;
        cap_train[l]    <= '0;
        cap_eq[l]       <= '0;
        cap_preset[l]   <= '0;
      end
    end else begin
      hit_ts1_pad  <= capture_clr_i ? '0 : det_ts1_pad;
      hit_ts2_pad  <= capture_clr_i ? '0 : det_ts2_pad;
      hit_ts1_link <= capture_clr_i ? '0 : det_ts1_link;
      hit_ts1_lane <= capture_clr_i ? '0 : det_ts1_lane;
      hit_ts2_cfg  <= capture_clr_i ? '0 : det_ts2_cfg;
      hit_any_ts   <= capture_clr_i ? '0 : det_any_ts;
      hit_ts_cut   <= capture_clr_i ? '0 : det_ts_cut;
      hit_ts1_blk  <= capture_clr_i ? '0 : det_ts1_blk;
      hit_inverted <= capture_clr_i ? '0 : det_inverted;
      hit_eq       <= capture_clr_i ? '0 : det_eq;
      hit_idle     <= capture_clr_i ? '0 : det_idle;
      hit_k        <= capture_clr_i ? '0 : det_k;
      sym_valid_q  <= capture_clr_i ? '0 : sym_valid_i;
      for (int unsigned l = 0; l < LANES; l++) begin
        cap_link_num[l] <= dcap_link_num[l];
        cap_lane_num[l] <= dcap_lane_num[l];
        cap_n_fts[l]    <= dcap_n_fts[l];
        cap_rate_id[l]  <= dcap_rate_id[l];
        cap_train[l]    <= dcap_train[l];
        cap_eq[l]       <= dcap_eq[l];
        cap_preset[l]   <= dcap_preset[l];
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Consecutive counters and field capture
  // ---------------------------------------------------------------------------
  logic [3:0] c_ts1_pad_q  [LANES];
  logic [3:0] c_ts2_pad_q  [LANES];
  logic [3:0] c_ts1_link_q [LANES];
  logic [3:0] c_ts1_lane_q [LANES];
  logic [3:0] c_ts2_cfg_q  [LANES];
  logic [3:0] c_idle_q     [LANES];

  logic [7:0]       link_num_q;
  logic [7:0]       n_fts_q;
  logic [7:0]       rate_id_q;
  logic [7:0]       train_q;
  logic [7:0]       lane_num_q     [LANES];
  logic [7:0]       lane_num_ref_q [LANES];
  logic             lane_num_seen_q;
  logic [LANES-1:0] inverted_q;
  logic             deskew_q;
  logic             ts_all_lanes;
  // Local copies of rate and lane enable. The TS counters above read
  // lane_en_rx_q, so the registers are declared here. They still update
  // with Stage IN and break the u_ltssm path into that stage.
  (* equivalent_register_removal = "no" *) logic             gf_gen3_rx_q;
  (* equivalent_register_removal = "no" *) logic [LANES-1:0] lane_en_rx_q;

  assign ts_all_lanes = ((hit_any_ts | ~lane_en_rx_q) == {LANES{1'b1}}) && (lane_en_rx_q != '0);

  // Next counter values (no capture_clr_i). Each threshold compare the
  // reductions below use is kept as a register, set from these, so the LTSSM
  // reads flops instead of 4-bit compares: its next state feeds capture_clr_i
  // back into these counters, and the loop did not fit one 4 ns cycle.
  logic [3:0] n_ts1_pad  [LANES];
  logic [3:0] n_ts2_pad  [LANES];
  logic [3:0] n_ts1_link [LANES];
  logic [3:0] n_ts1_lane [LANES];
  logic [3:0] n_ts2_cfg  [LANES];
  logic [3:0] n_idle     [LANES];

  function automatic logic [3:0] cnt_inc(input logic hit, input logic [3:0] c);
    return hit ? ((c == CNT_MAX) ? CNT_MAX : c + 4'd1) : 4'd0;
  endfunction

  always_comb begin
    for (int unsigned l = 0; l < LANES; l++) begin
      n_ts1_pad[l]  = c_ts1_pad_q[l];
      n_ts2_pad[l]  = c_ts2_pad_q[l];
      n_ts1_link[l] = c_ts1_link_q[l];
      n_ts1_lane[l] = c_ts1_lane_q[l];
      n_ts2_cfg[l]  = c_ts2_cfg_q[l];
      n_idle[l]     = c_idle_q[l];
      if (hit_ts_cut[l] && !hit_any_ts[l]) begin
        n_ts1_pad[l]  = 4'd0;
        n_ts2_pad[l]  = 4'd0;
        n_ts1_link[l] = 4'd0;
        n_ts1_lane[l] = 4'd0;
        n_ts2_cfg[l]  = 4'd0;
      end
      // A TS of one shape breaks the run of every other shape.
      if (hit_any_ts[l]) begin
        n_ts1_pad[l]  = cnt_inc(hit_ts1_pad[l],  c_ts1_pad_q[l]);
        n_ts2_pad[l]  = cnt_inc(hit_ts2_pad[l],  c_ts2_pad_q[l]);
        n_ts1_link[l] = cnt_inc(hit_ts1_link[l], c_ts1_link_q[l]);
        n_ts1_lane[l] = cnt_inc(hit_ts1_lane[l], c_ts1_lane_q[l]);
        n_ts2_cfg[l]  = cnt_inc(hit_ts2_cfg[l],  c_ts2_cfg_q[l]);
      end
      // Idle Symbol Times: descrambled 00h only; any K or non-zero D restarts.
      if (hit_k[l] || (sym_valid_q[l] && !hit_idle[l] && !hit_any_ts[l]))
        n_idle[l] = 4'd0;
      else if (hit_idle[l])
        n_idle[l] = (c_idle_q[l] >= (CNT_MAX - IDLE_STEP)) ? CNT_MAX
                                                           : c_idle_q[l] + IDLE_STEP;
    end
  end

  // Threshold flags, one per lane: {ts1_pad>=TS, ts2_pad>=TS, ts1_link>=NUM,
  // ts1_lane>=NUM, ts1_lane>=TS, ts2_cfg>=TS, idle>=IDLE}.
  logic [LANES-1:0] ge_ts1_pad_q, ge_ts2_pad_q, ge_ts1_link_q, ge_ts1_lane_q;
  logic [LANES-1:0] ge_ts1_lane_ts_q, ge_ts2_cfg_q, ge_idle_q;

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ge_ts1_pad_q     <= {LANES{4'd0 >= TH_TS}};
      ge_ts2_pad_q     <= {LANES{4'd0 >= TH_TS}};
      ge_ts1_link_q    <= {LANES{4'd0 >= TH_NUM}};
      ge_ts1_lane_q    <= {LANES{4'd0 >= TH_NUM}};
      ge_ts1_lane_ts_q <= {LANES{4'd0 >= TH_TS}};
      ge_ts2_cfg_q     <= {LANES{4'd0 >= TH_TS}};
      ge_idle_q        <= {LANES{4'd0 >= TH_IDLE}};
    end else if (capture_clr_i) begin
      ge_ts1_pad_q     <= {LANES{4'd0 >= TH_TS}};
      ge_ts2_pad_q     <= {LANES{4'd0 >= TH_TS}};
      ge_ts1_link_q    <= {LANES{4'd0 >= TH_NUM}};
      ge_ts1_lane_q    <= {LANES{4'd0 >= TH_NUM}};
      ge_ts1_lane_ts_q <= {LANES{4'd0 >= TH_TS}};
      ge_ts2_cfg_q     <= {LANES{4'd0 >= TH_TS}};
      ge_idle_q        <= {LANES{4'd0 >= TH_IDLE}};
    end else begin
      for (int unsigned l = 0; l < LANES; l++) begin
        ge_ts1_pad_q[l]     <= (n_ts1_pad[l]  >= TH_TS);
        ge_ts2_pad_q[l]     <= (n_ts2_pad[l]  >= TH_TS);
        ge_ts1_link_q[l]    <= (n_ts1_link[l] >= TH_NUM);
        ge_ts1_lane_q[l]    <= (n_ts1_lane[l] >= TH_NUM);
        ge_ts1_lane_ts_q[l] <= (n_ts1_lane[l] >= TH_TS);
        ge_ts2_cfg_q[l]     <= (n_ts2_cfg[l]  >= TH_TS);
        ge_idle_q[l]        <= (n_idle[l]     >= TH_IDLE);
      end
    end
  end

`ifndef SYNTHESIS
  always @(posedge pclk_i)
    if (rst_ni)
      for (int unsigned l = 0; l < LANES; l++)
        if ({ge_ts1_pad_q[l], ge_ts2_pad_q[l], ge_ts1_link_q[l], ge_ts1_lane_q[l],
             ge_ts1_lane_ts_q[l], ge_ts2_cfg_q[l], ge_idle_q[l]} !==
            {c_ts1_pad_q[l] >= TH_TS, c_ts2_pad_q[l] >= TH_TS, c_ts1_link_q[l] >= TH_NUM,
             c_ts1_lane_q[l] >= TH_NUM, c_ts1_lane_q[l] >= TH_TS, c_ts2_cfg_q[l] >= TH_TS,
             c_idle_q[l] >= TH_IDLE})
          $error("rivet_mac_os_rx: lane %0d threshold flags do not match the counters", l);
`endif

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int unsigned l = 0; l < LANES; l++) begin
        c_ts1_pad_q[l]    <= '0;
        c_ts2_pad_q[l]    <= '0;
        c_ts1_link_q[l]   <= '0;
        c_ts1_lane_q[l]   <= '0;
        c_ts2_cfg_q[l]    <= '0;
        c_idle_q[l]       <= '0;
        lane_num_q[l]     <= '0;
        lane_num_ref_q[l] <= '0;
      end
      link_num_q      <= '0;
      n_fts_q         <= '0;
      rate_id_q       <= '0;
      train_q         <= '0;
      lane_num_seen_q <= 1'b0;
      inverted_q      <= '0;
      deskew_q        <= 1'b0;
    end else if (capture_clr_i) begin
      for (int unsigned l = 0; l < LANES; l++) begin
        c_ts1_pad_q[l]    <= '0;
        c_ts2_pad_q[l]    <= '0;
        c_ts1_link_q[l]   <= '0;
        c_ts1_lane_q[l]   <= '0;
        c_ts2_cfg_q[l]    <= '0;
        c_idle_q[l]       <= '0;
        lane_num_ref_q[l] <= lane_num_q[l];
      end
      lane_num_seen_q <= 1'b0;
      inverted_q      <= '0;
      deskew_q        <= 1'b0;
    end else begin
      if (ts_all_lanes) deskew_q <= 1'b1;

      for (int unsigned l = 0; l < LANES; l++) begin
        c_ts1_pad_q[l]  <= n_ts1_pad[l];
        c_ts2_pad_q[l]  <= n_ts2_pad[l];
        c_ts1_link_q[l] <= n_ts1_link[l];
        c_ts1_lane_q[l] <= n_ts1_lane[l];
        c_ts2_cfg_q[l]  <= n_ts2_cfg[l];
        c_idle_q[l]     <= n_idle[l];
        if (hit_any_ts[l]) begin
          if (hit_inverted[l]) inverted_q[l] <= 1'b1;

          if (!hit_ts1_pad[l] && !hit_ts2_pad[l]) begin
            lane_num_q[l]   <= cap_lane_num[l];
            lane_num_seen_q <= 1'b1;
          end
          // Every lane of a Link carries the same Link number and rate ID.
          if (lane_en_rx_q[l]) begin
            link_num_q <= cap_link_num[l];
            n_fts_q    <= cap_n_fts[l];
            rate_id_q  <= cap_rate_id[l];
            train_q    <= cap_train[l];
          end
        end
      end
    end
  end

  // Presets for 8.0 GT/s, from the TS2s of Recovery.RcvrCfg at 2.5 or 5.0 GT/s
  // (4.2.6.4.4). The TS2s of Configuration are standard and clear them.
  logic [LANES-1:0] preset_vld_q;
  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      preset_vld_q   <= '0;
      rx_eq_preset_o <= '0;
    end else if (!rivet_pkg::rivet_pipe_block_rate(rate_i)) begin
      for (int unsigned l = 0; l < LANES; l++) begin
        if (hit_ts2_cfg[l]) begin
          preset_vld_q[l] <= hit_eq[l];
          if (hit_eq[l]) rx_eq_preset_o[4*l +: 4] <= cap_preset[l];
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Reductions over enabled lanes
  // ---------------------------------------------------------------------------
  always_comb begin
    ts1_pad_all_o  = 1'b1;
    ts2_pad_all_o  = 1'b1;
    ts1_link_all_o = 1'b1;
    ts1_lane_all_o = 1'b1;
    ts2_cfg_all_o  = 1'b1;
    ts_lock_all_o  = 1'b1;
    idle_all_o     = 1'b1;
    ts1_pad_any_o  = 1'b0;
    ts2_pad_any_o  = 1'b0;
    ts1_link_any_o = 1'b0;
    ts1_lane_any_o = 1'b0;
    ts2_cfg_any_o  = 1'b0;
    idle_any_o     = 1'b0;
    idle_sym_any_o = 1'b0;
    ts_rx_any_o    = 1'b0;

    for (int unsigned l = 0; l < LANES; l++) begin
      if (lane_en_rx_q[l]) begin
        ts1_pad_all_o  &= ge_ts1_pad_q[l];
        ts2_pad_all_o  &= ge_ts2_pad_q[l];
        ts1_link_all_o &= ge_ts1_link_q[l];
        ts1_lane_all_o &= ge_ts1_lane_q[l];
        ts2_cfg_all_o  &= ge_ts2_cfg_q[l];
        ts_lock_all_o  &= ge_ts1_lane_ts_q[l] || ge_ts2_cfg_q[l];
        idle_all_o     &= ge_idle_q[l];

        ts1_pad_any_o  |= ge_ts1_pad_q[l];
        ts2_pad_any_o  |= ge_ts2_pad_q[l];
        ts1_link_any_o |= ge_ts1_link_q[l];
        ts1_lane_any_o |= ge_ts1_lane_q[l];
        ts2_cfg_any_o  |= ge_ts2_cfg_q[l];
        idle_any_o     |= ge_idle_q[l];
        idle_sym_any_o |= hit_idle[l];
        ts_rx_any_o    |= hit_any_ts[l];
      end
    end

    if (lane_en_rx_q == '0) begin
      ts_lock_all_o  = 1'b0;
      ts1_pad_all_o  = 1'b0;
      ts2_pad_all_o  = 1'b0;
      ts1_link_all_o = 1'b0;
      ts1_lane_all_o = 1'b0;
      ts2_cfg_all_o  = 1'b0;
      idle_all_o     = 1'b0;
    end
  end

  always_comb begin
    ts1_link_lanes_o = '0;
    ts1_lane_lanes_o = '0;
    for (int unsigned l = 0; l < LANES; l++) begin
      ts1_link_lanes_o[l] = ge_ts1_link_q[l];
      ts1_lane_lanes_o[l] = ge_ts1_lane_q[l];
    end
  end

  always_comb begin
    rx_lane_num_o = '0;
    for (int unsigned l = 0; l < LANES; l++) rx_lane_num_o[8*l +: 8] = lane_num_q[l];
  end

  always_comb begin
    rx_lane_num_changed_o = 1'b0;
    if (lane_num_seen_q) begin
      for (int unsigned l = 0; l < LANES; l++) begin
        if (lane_en_rx_q[l] && (lane_num_q[l] != lane_num_ref_q[l])) rx_lane_num_changed_o = 1'b1;
      end
    end
  end

  assign rx_link_num_o       = link_num_q;
  assign rx_n_fts_o          = n_fts_q;
  assign rx_rate_id_o        = rate_id_q;
  assign rx_train_ctrl_o     = train_q;
  assign rx_ts1_eq_vld_o     = hit_ts1_blk;
  assign rx_ts1_eq_break_o   = (hit_any_ts | hit_ts_cut) & ~hit_ts1_blk;
  always_comb
    for (int unsigned l = 0; l < LANES; l++) rx_ts1_eq_o[32*l +: 32] = cap_eq[l];
  assign rx_eq_preset_vld_o  = preset_vld_q;
  assign polarity_inverted_o = inverted_q;
  assign deskew_done_o       = (LANES == 1) ? 1'b1 : deskew_q;

  // RxStatus errors that the LTSSM treats as loss of a trained link. SKP
  // add/remove are expected elastic-buffer activity, not errors.
  // So is a framing error in the 128b/130b data stream (4.2.2.3.4).
  logic blk_ferr;
  always_comb begin
    rx_err_o = blk_ferr;
    for (int unsigned l = 0; l < LANES; l++) begin
      if (lane_en_rx_q[l]) begin
        case (rxstatus_i[3*l +: 3])
          RIVET_RXSTATUS_DECODE_ERR,
          RIVET_RXSTATUS_EB_OVERFLOW,
          RIVET_RXSTATUS_EB_UNDERFLOW,
          RIVET_RXSTATUS_DISPARITY: rx_err_o = 1'b1;
          default: ;
        endcase
      end
    end
  end

  // Local copies of LTSSM control for packet receive. Packets move at 8b/10b
  // on the 16-bit PIPE, at 8 GT/s on the 32-bit one, and at 16 GT/s on the
  // 64-bit one.
  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      gf_gen3_rx_q <= 1'b0;
      lane_en_rx_q <= '0;
    end else begin
      gf_gen3_rx_q <= ((PIPE_DATA_WIDTH == 32) && (rate_i == RIVET_PIPE_RATE_GEN3)) ||
                      ((PIPE_DATA_WIDTH == 64) && (rate_i == RIVET_PIPE_RATE_GEN4));
      lane_en_rx_q <= lane_en_i;
    end
  end

  if (PIPE_DATA_WIDTH >= 32) begin : g_rx_blk
    // 128b/130b data stream: one symbol time per lane after the other.
    localparam int unsigned NDW = PIPE_DATA_WIDTH / 8;
    logic [32*NDW-1:0] blk_data;
    logic [3:0]        blk_ndw;

    always_comb begin
      logic [2:0] n_l;
      logic [1:0] act [4];
      n_l = '0;
      for (int unsigned i = 0; i < 4; i++) act[i] = '0;
      for (int unsigned l = 0; l < LANES; l++) begin
        if (lane_en_rx_q[l]) begin
          act[n_l[1:0]] = 2'(l);
          n_l           = n_l + 3'd1;
        end
      end
      blk_data = '0;
      for (int unsigned s = 0; s < SYMS; s++) begin
        for (int unsigned k = 0; k < LANES; k++) begin
          automatic logic [7:0] b = '0;
          for (int unsigned l = 0; l < LANES; l++)
            if ((3'(k) < n_l) && (act[k] == 2'(l))) b = sym_data_i[PIPE_DATA_WIDTH*l + 8*s +: 8];
          if (n_l == 3'd1)      begin if (k == 0) blk_data[8*s +: 8]          = b; end
          else if (n_l == 3'd2) begin if (k < 2)  blk_data[8*(2*s + k) +: 8]  = b; end
          else                                    blk_data[8*(4*s + k) +: 8]  = b;
        end
      end
      // SYMS symbols on each lane, four to a DW.
      blk_ndw = 4'((SYMS / 4) * ((n_l >= 3'd4) ? 4 : ((n_l >= 3'd2) ? 2 : 1)));
    end

    rivet_mac_rx_blk #(.NDW(NDW)) u_rx_blk (
      .clk_i        (pclk_i),
      .rst_ni       (rst_ni),
      .en_i         (gf_gen3_rx_q),
      .valid_i      (sym_valid_i[0] && lane_en_rx_q[0]),
      .os_i         (os_block_i[0]),
      .ndw_i        (blk_ndw),
      .data_i       (blk_data),
      .frame_err_o  (blk_ferr),
      .beat_o       (dll_rx_beat_o),
      .beat_valid_o (dll_rx_valid_o),
      .beat_ready_i (dll_rx_ready_i)
    );
  end else begin : g_rx_8b10b
  assign blk_ferr = 1'b0;

  // ---------------------------------------------------------------------------
  // Packet framing RX: SDP + 6 D-bytes + END, or STP + N D-bytes + END/EDB
  // striped across enabled lanes (Gen2 16b PIPE).
  // Stage P0 pre-decodes framing tokens per symbol slot; Stage P1 packs TLP
  // bytes through a 16-byte gearbox into a circular block RAM. Playback of
  // one frame overlaps capture of the next, so a 4 KB completion does not
  // stall the wire for a second copy.
  // ---------------------------------------------------------------------------
  // A 32-bit PIPE symbol time is 16 bytes. Playback hands the DLL that
  // much per beat. The 16-bit PIPE stays at 8 bytes.
  // Playback beat. Gen2 is 8 bytes, Gen3 is 16, Gen4 (64-bit PIPE) is 32.
  localparam int unsigned RX_PLAY_B  = (PIPE_DATA_WIDTH >= 64) ? 32 :
                                       (PIPE_DATA_WIDTH == 32) ? 16 : 8;
  // Gen4 only. Playback starts once one beat is in RAM, while capture
  // of that frame is still running.
  localparam bit           RX_CUT     = (PIPE_DATA_WIDTH >= 64);
  localparam int unsigned RX_PLAY_W  = RX_PLAY_B / 8;
  localparam int unsigned TLP_FRAME_MAX = RIVET_MAC_TLP_BUF_BYTES;
  // Eight max-payload frames in flight. Playback cannot drain while the
  // DLL is still presenting the previous frame, so the wire runs ahead.
  localparam int unsigned TLP_RAM_N  = 4096;
  localparam int unsigned TLP_AW     = 12;
  localparam int unsigned TLP_Q      = 16;

  typedef enum logic [2:0] {
    RX_IDLE    = 3'b000,
    RX_BODY    = 3'b001,
    RX_HOLD    = 3'b010,
    RX_TLP     = 3'b011,
    RX_TLP_OUT = 3'b100
  } rx_pkt_e;

  // Stage P0: registered dense (hole-free) per-symbol token flags
  logic             p0_lanes_ok_q;
  logic [5:0]       p0_cnt_q;
  logic [NSYM-1:0]  p0_sdp_q;
  logic [NSYM-1:0]  p0_stp_q;
  logic [NSYM-1:0]  p0_end_q;
  logic [NSYM-1:0]  p0_edb_q;
  logic [NSYM-1:0]  p0_k_q;
  logic [NSYM-1:0]  p0_nz_q;
  logic [7:0]       p0_data_q [0:NSYM-1];
  // Stage P0a: pre-decoded first start token (SDP/STP) & after-start mask so
  // RX_IDLE does not chain prio32(start_m) into prio32(tail_m) / 32:1 muxes.
  logic             p0a_lanes_ok_q;
  logic [5:0]       p0a_cnt_q;
  logic [NSYM-1:0]  p0a_end_q;
  logic [NSYM-1:0]  p0a_edb_q;
  logic [NSYM-1:0]  p0a_k_q;
  logic [NSYM-1:0]  p0a_nz_q;
  logic [7:0]       p0a_data_q [0:NSYM-1];
  logic             p0a_saw_sdp_q;
  logic             p0a_saw_stp_q;
  logic [4:0]       p0a_start_idx_q;
  logic [5:0]       p0a_base_q;
  logic [31:0]      p0a_after_start_q;
  // Raw token detect is per symbol. All SYMS symbols on a lane share one
  // enable bit, so lane-periodic compaction packs enabled symbols into
  // dense slots 0..gf_raw_cnt-1. Two register stages (in_*_q, g0_*_q) carry
  // them to P0.
  logic              gf_ok_c;
  logic [5:0]        gf_raw_cnt_c;
  logic [NSYM-1:0]   gf_sdp_c, gf_stp_c, gf_end_c, gf_edb_c, gf_k_c;
  logic [8*NSYM-1:0] gf_data_pack;

  logic              in_ok_q;
  logic [5:0]        in_cnt_q;
  logic [NSYM-1:0]   in_sdp_q, in_stp_q, in_end_q, in_edb_q, in_k_q;
  logic [8*NSYM-1:0] in_data_q;
  logic              g0_ok_q;
  logic [5:0]        g0_cnt_q;
  logic [NSYM-1:0]   g0_sdp_q, g0_stp_q, g0_end_q, g0_edb_q, g0_k_q;
  logic [8*NSYM-1:0] g0_data_q;

  // Balanced 32-bit priority encoder (lowest set bit).
  function automatic logic [5:0] prio32(input logic [31:0] m);
    logic [7:0]  g_v;
    logic [1:0]  g_i [8];
    logic [1:0]  h_v;
    logic [3:0]  h_i [2];
    logic        v;
    logic [4:0]  idx;
    for (int unsigned g = 0; g < 8; g++) begin
      g_v[g] = |m[4*g +: 4];
      if      (m[4*g + 0]) g_i[g] = 2'd0;
      else if (m[4*g + 1]) g_i[g] = 2'd1;
      else if (m[4*g + 2]) g_i[g] = 2'd2;
      else                 g_i[g] = 2'd3;
    end
    for (int unsigned h = 0; h < 2; h++) begin
      h_v[h] = |g_v[4*h +: 4];
      if      (g_v[4*h + 0]) h_i[h] = {2'd0, g_i[4*h + 0]};
      else if (g_v[4*h + 1]) h_i[h] = {2'd1, g_i[4*h + 1]};
      else if (g_v[4*h + 2]) h_i[h] = {2'd2, g_i[4*h + 2]};
      else                   h_i[h] = {2'd3, g_i[4*h + 3]};
    end
    v   = h_v[0] || h_v[1];
    idx = h_v[0] ? {1'b0, h_i[0]} : {1'b1, h_i[1]};
    return {v, idx};
  endfunction

  always_comb begin
    logic [LANES-1:0] lane_e;
    logic [2:0]       lane_k;
    logic [1:0]       act_l [4];
    logic [5:0]       lane_cnt_c;
    logic [NSYM-1:0]  raw_sdp, raw_stp, raw_end, raw_edb, raw_k;
    logic [7:0]       raw_data [0:NSYM-1];

    gf_ok_c = sym_valid_i[0] && lane_en_rx_q[0];

    // Keep gf_ok_c (sym_valid_i[0]) out of lane_e/lane_k/gf_data_pack so the
    // descrambler valid bit does not feed the crossbar.
    lane_k = 3'd0;
    for (int unsigned i = 0; i < 4; i++) act_l[i] = 2'd0;
    for (int unsigned l = 0; l < LANES; l++) begin
      lane_e[l] = lane_en_rx_q[l];
      if (lane_e[l]) begin
        act_l[lane_k[1:0]] = 2'(l);
        lane_k             = lane_k + 3'd1;
      end
    end

    raw_sdp = '0;
    raw_stp = '0;
    raw_end = '0;
    raw_edb = '0;
    raw_k   = '0;
    for (int unsigned p = 0; p < NSYM; p++) raw_data[p] = '0;
    for (int unsigned s = 0; s < SYMS; s++) begin
      for (int unsigned l = 0; l < LANES; l++) begin
        automatic int unsigned p = s * LANES + l;
        automatic logic [7:0] b = sym_data_i[PIPE_DATA_WIDTH*l + 8*s +: 8];
        automatic logic k = (s < 2) ? sym_datak_i[2*l + s] : 1'b0;
        automatic logic e = lane_e[l];
        raw_sdp[p]  = e && k && (b == RIVET_SYM_SDP);
        raw_stp[p]  = e && k && (b == RIVET_SYM_STP);
        raw_end[p]  = e && k && (b == RIVET_SYM_END);
        raw_edb[p]  = e && k && (b == RIVET_SYM_EDB);
        raw_k[p]    = e && k;
        raw_data[p] = b;
      end
    end

    lane_cnt_c   = 6'(SYMS) * {3'd0, lane_k};
    gf_raw_cnt_c = gf_ok_c ? lane_cnt_c : 6'd0;
    gf_sdp_c     = '0;
    gf_stp_c     = '0;
    gf_end_c     = '0;
    gf_edb_c     = '0;
    gf_k_c       = '0;
    gf_data_pack = '0;
    for (int unsigned d = 0; d < NSYM; d++) begin
      if (6'(d) < lane_cnt_c) begin
        automatic int unsigned src_p;
        case (lane_k)
          3'd1:    src_p = d * LANES + int'(act_l[0]);
          3'd2:    src_p = (d >> 1) * LANES + int'(act_l[d[0]]);
          3'd3:    src_p = (d / 3) * LANES + int'(act_l[d % 3]);
          default: src_p = d;
        endcase
        if (src_p < NSYM) begin
          gf_sdp_c[d]            = gf_ok_c && raw_sdp[src_p];
          gf_stp_c[d]            = gf_ok_c && raw_stp[src_p];
          gf_end_c[d]            = gf_ok_c && raw_end[src_p];
          gf_edb_c[d]            = gf_ok_c && raw_edb[src_p];
          gf_k_c[d]              = gf_ok_c && raw_k[src_p];
          gf_data_pack[8*d +: 8] = raw_data[src_p];
        end
      end
    end
  end

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      in_ok_q          <= 1'b0;
      in_cnt_q         <= '0;
      in_sdp_q         <= '0;
      in_stp_q         <= '0;
      in_end_q         <= '0;
      in_edb_q         <= '0;
      in_k_q           <= '0;
      in_data_q        <= '0;
      g0_ok_q          <= 1'b0;
      g0_cnt_q         <= '0;
      g0_sdp_q         <= '0;
      g0_stp_q         <= '0;
      g0_end_q         <= '0;
      g0_edb_q         <= '0;
      g0_k_q           <= '0;
      g0_data_q        <= '0;
      p0_lanes_ok_q    <= 1'b0;
      p0_cnt_q         <= '0;
      p0_sdp_q         <= '0;
      p0_stp_q         <= '0;
      p0_end_q         <= '0;
      p0_edb_q         <= '0;
      p0_k_q           <= '0;
      p0_nz_q          <= '0;
      for (int unsigned p = 0; p < NSYM; p++) p0_data_q[p] <= '0;
      p0a_lanes_ok_q    <= 1'b0;
      p0a_cnt_q         <= '0;
      p0a_end_q         <= '0;
      p0a_edb_q         <= '0;
      p0a_k_q           <= '0;
      p0a_nz_q          <= '0;
      for (int unsigned p = 0; p < NSYM; p++) p0a_data_q[p] <= '0;
      p0a_saw_sdp_q     <= 1'b0;
      p0a_saw_stp_q     <= 1'b0;
      p0a_start_idx_q   <= '0;
      p0a_base_q        <= '0;
      p0a_after_start_q <= '0;
    end else begin
      in_ok_q   <= gf_ok_c;
      in_cnt_q  <= gf_raw_cnt_c;
      in_sdp_q  <= gf_sdp_c;
      in_stp_q  <= gf_stp_c;
      in_end_q  <= gf_end_c;
      in_edb_q  <= gf_edb_c;
      in_k_q    <= gf_k_c;
      in_data_q <= gf_data_pack;

      g0_ok_q   <= in_ok_q;
      g0_cnt_q  <= in_cnt_q;
      g0_sdp_q  <= in_sdp_q;
      g0_stp_q  <= in_stp_q;
      g0_end_q  <= in_end_q;
      g0_edb_q  <= in_edb_q;
      g0_k_q    <= in_k_q;
      g0_data_q <= in_data_q;

      p0_lanes_ok_q <= g0_ok_q;
      p0_cnt_q      <= g0_cnt_q;
      p0_sdp_q      <= g0_sdp_q;
      p0_stp_q      <= g0_stp_q;
      p0_end_q      <= g0_end_q;
      p0_edb_q      <= g0_edb_q;
      p0_k_q        <= g0_k_q;
      for (int unsigned p = 0; p < NSYM; p++) begin
        p0_data_q[p] <= g0_data_q[8*p +: 8];
        p0_nz_q[p]   <= (g0_data_q[8*p +: 8] != 8'h00);
      end

      // Stage P0a: pre-decode first SDP/STP index & after-start mask.
      p0a_lanes_ok_q <= p0_lanes_ok_q;
      p0a_cnt_q      <= p0_cnt_q;
      p0a_end_q      <= p0_end_q;
      p0a_edb_q      <= p0_edb_q;
      p0a_k_q        <= p0_k_q;
      p0a_nz_q       <= p0_nz_q;
      for (int unsigned p = 0; p < NSYM; p++) p0a_data_q[p] <= p0_data_q[p];
      begin
        automatic logic [31:0] sdp_w = '0;
        automatic logic [31:0] stp_w = '0;
        automatic logic [31:0] sm;
        automatic logic [31:0] po;
        automatic logic [5:0]  sp;
        for (int unsigned i = 0; i < NSYM; i++) begin
          sdp_w[i] = p0_sdp_q[i];
          stp_w[i] = p0_stp_q[i];
        end
        sm = sdp_w | stp_w;
        po = {sm[30:0], 1'b0};
        po = po | {po[30:0], 1'b0};
        po = po | {po[29:0], 2'b0};
        po = po | {po[27:0], 4'b0};
        po = po | {po[23:0], 8'b0};
        p0a_after_start_q <= po | {po[15:0], 16'b0};
        sp = prio32(sm);
        p0a_start_idx_q <= sp[4:0];
        p0a_base_q      <= {1'b0, sp[4:0]} + 6'd1;
        p0a_saw_sdp_q   <= sp[5] && sdp_w[sp[4:0]];
        p0a_saw_stp_q   <= sp[5] && !sdp_w[sp[4:0]] && stp_w[sp[4:0]];
      end
    end
  end

  rx_pkt_e                rx_pkt_q, rx_pkt_d;
  logic [63:0]            rx_body_q, rx_body_d;
  logic [3:0]             rx_cnt_q, rx_cnt_d;
  logic                   rx_err_pkt_q, rx_err_pkt_d;
  logic                   dll_beat_valid_q, dll_beat_valid_d;
  rivet_dll_mac_rx_beat_t dll_beat_q, dll_beat_d;

  logic                    tlp_ram_we;
  logic [TLP_AW-1:0]       tlp_ram_waddr;
  logic [63:0]             tlp_ram_wdata;
  // Second write in the same cycle. A Gen3 x4 data beat is 16 bytes, and
  // the accumulator holds only seven, so the extra word cannot wait.
  logic                    tlp_ram_we2;
  logic [TLP_AW-1:0]       tlp_ram_waddr2;
  logic [63:0]             tlp_ram_wdata2;
  // Gen4 x4 delivers 32 bytes in one beat. Two write ports hold 16.
  logic                    tlp_ram_we3;
  logic [TLP_AW-1:0]       tlp_ram_waddr3;
  logic [63:0]             tlp_ram_wdata3;
  logic                    tlp_ram_we4;
  logic [TLP_AW-1:0]       tlp_ram_waddr4;
  logic [63:0]             tlp_ram_wdata4;
  logic [63:0]             tlp_raw [4];
  logic                    tlp_use_hi_q, tlp_use_c_q, tlp_use_d_q;
  logic [63:0]             tlp_ram_rd_q;
  logic [63:0]             tlp_ram_rd_hi_q;
  logic [63:0]             tlp_ram_rd_c_q;
  logic [63:0]             tlp_ram_rd_d_q;
  logic                    tlp_rd_issue;

  logic [55:0]             tlp_acc_q, tlp_acc_d;
  logic [2:0]              tlp_acc_cnt_q, tlp_acc_cnt_d;
  logic [TLP_AW-1:0]       tlp_wr_slot_q, tlp_wr_slot_d;
  logic [TLP_AW-1:0]       tlp_base_q, tlp_base_d;
  logic [12:0]             tlp_len_q, tlp_len_d;
  logic                    tlp_tail_pend_q, tlp_tail_pend_d;
  logic                    tlp_err_q, tlp_err_d;
  // *_null: the TLP ended in EDB. A nullified TLP is dropped with no Nak.
  logic                    tlp_null_q, tlp_null_d;
  logic                    frame_push_null_d;
  logic                    q_null [0:TLP_Q-1];
  logic                    rd_null_q, rd_null_d;
  logic                    st_null_q, st_null_d;
  logic                    frame_push_d;
  logic [TLP_AW-1:0]       frame_push_base_d;
  logic [12:0]             frame_push_len_d;
  logic                    frame_push_err_d;
  logic [TLP_AW-1:0]       q_base [0:TLP_Q-1];
  logic [12:0]             q_len  [0:TLP_Q-1];
  logic                    q_err  [0:TLP_Q-1];
  logic [4:0]              q_wptr_q, q_rptr_q, q_count_q;
  logic                    rd_pop;
  logic [1:0]              rd_ph_q, rd_ph_d;
  logic [12:0]             rd_rem_q, rd_rem_d;
  logic                    rd_sop_q, rd_sop_d;
  logic                    rd_err_q, rd_err_d;
  logic [TLP_AW-1:0]       rd_addr_q, rd_addr_d;
  logic [2:0]              rd_words;
  logic [11:0]             rd_drop;
  logic [12:0]             used_q;
  // Live playback of the frame still being captured. Gen4 pipe only.
  logic                    live_q, live_d;
  logic                    live_closed_q, live_closed_d;
  logic [12:0]             live_len_q, live_len_d;
  logic [12:0]             live_sent_q, live_sent_d;
  logic [12:0]             live_rem_q;
  logic [TLP_AW-1:0]       live_base_q, live_base_d;
  // A finished DLLP waits here when the beat slot is busy. Framing stays in
  // IDLE/RX_TLP so the next TLP is not dropped while the DLLP waits.
  logic                    dllp_park_q, dllp_park_d;
  logic [63:0]             dllp_park_data_q, dllp_park_data_d;
  logic                    dllp_park_err_q, dllp_park_err_d;
  logic                    dllp_park_ld;

  // Stage P1 pipeline between P0 framing decode and TLP RAM store/used_q.
  logic                    st_valid_q, st_valid_d;
  logic                    st_start_q, st_start_d;
  logic                    st_done_q, st_done_d;
  logic                    st_err_q, st_err_d;
  logic [5:0]              st_n_q, st_n_d;
  logic [255:0]            st_data_q, st_data_d;
  logic                    st_open_q, st_open_d;
  logic [12:0]             rx_tlp_cnt_q, rx_tlp_cnt_d;
  // Gen1/Gen2 16-bit PIPE: a packet can start in the cycle another ends
  // (END, then STP or SDP at a later symbol). A TLP start found that way
  // waits here one cycle and goes out merged with the next bytes, because
  // the segment port carries one segment per cycle.
  logic                    carry_v_q, carry_v_d;
  logic [5:0]              carry_n_q, carry_n_d;
  logic [63:0]             carry_q, carry_d;
  logic                    used_hi_q;

  logic [TLP_AW-1:0] tlp_raddr1, tlp_raddr2, tlp_raddr3;

  assign tlp_raddr1 = rd_addr_q + TLP_AW'(1);
  assign tlp_raddr2 = rd_addr_q + TLP_AW'(2);
  assign tlp_raddr3 = rd_addr_q + TLP_AW'(3);
  assign tlp_ram_rd_q    = tlp_raw[0];
  assign tlp_ram_rd_hi_q = tlp_use_hi_q ? tlp_raw[1] : '0;
  assign tlp_ram_rd_c_q  = tlp_use_c_q  ? tlp_raw[2] : '0;
  assign tlp_ram_rd_d_q  = tlp_use_d_q  ? tlp_raw[3] : '0;

  rivet_ram_lane4 #(.DEPTH(TLP_RAM_N)) u_tlp_ram (
    .clk_i   (pclk_i),
    .rst_ni  (rst_ni),
    .we_i    ({tlp_ram_we4, tlp_ram_we3, tlp_ram_we2, tlp_ram_we}),
    .waddr_i ('{tlp_ram_waddr, tlp_ram_waddr2, tlp_ram_waddr3, tlp_ram_waddr4}),
    .wdata_i ('{tlp_ram_wdata, tlp_ram_wdata2, tlp_ram_wdata3, tlp_ram_wdata4}),
    .re_i    (tlp_rd_issue),
    .raddr_i ('{rd_addr_q, tlp_raddr1, tlp_raddr2, tlp_raddr3}),
    .rdata_o (tlp_raw)
  );

  // Pack payload bytes into RAM words. A tail flush already owns port 0,
  // so nport starts at 1 in that cycle. At most four words (32 bytes).
  task automatic rx_push_word(
      inout int unsigned       nport,
      input logic [63:0]       word,
      input logic [TLP_AW-1:0] addr
  );
    if (nport == 0) begin
      tlp_ram_we    = 1'b1;
      tlp_ram_waddr = addr;
      tlp_ram_wdata = word;
    end else if (nport == 1) begin
      tlp_ram_we2    = 1'b1;
      tlp_ram_waddr2 = addr;
      tlp_ram_wdata2 = word;
    end else if (nport == 2) begin
      tlp_ram_we3    = 1'b1;
      tlp_ram_waddr3 = addr;
      tlp_ram_wdata3 = word;
    end else if (nport == 3) begin
      tlp_ram_we4    = 1'b1;
      tlp_ram_waddr4 = addr;
      tlp_ram_wdata4 = word;
    end
    if (nport < 4)
      nport = nport + 1;
  endtask

  task automatic rx_store(
      input  logic [319:0]       raw_b_bytes,
      input  int unsigned        nbytes,
      inout  logic [TLP_AW-1:0]  slot,
      output logic [55:0]        acc,
      output logic [2:0]         acc_n,
      inout  int unsigned        nport,
      output logic               overflow
  );
    logic [5:0] n6;
    logic [2:0] nwords;
    logic [2:0] avail_p;
    logic [2:0] take_w;
    logic [55:0] tail_w;
    acc      = '0;
    acc_n    = '0;
    overflow = 1'b0;
    n6       = 6'(nbytes);
    nwords   = n6[5:3];
    avail_p  = (nport >= 4) ? 3'd0 : 3'(4 - nport);
    take_w   = (nwords > avail_p) ? avail_p : nwords;
    for (int unsigned step = 0; step < 4; step++) begin
      if (3'(step) < take_w) begin
        rx_push_word(nport, raw_b_bytes[64*step +: 64], slot);
        slot = slot + TLP_AW'(1);
      end
    end
    if (nwords > avail_p) begin
      overflow = 1'b1;
    end else begin
      acc_n = n6[2:0];
      case (nwords)
        3'd0:    tail_w = raw_b_bytes[55:0];
        3'd1:    tail_w = raw_b_bytes[119:64];
        3'd2:    tail_w = raw_b_bytes[183:128];
        3'd3:    tail_w = raw_b_bytes[247:192];
        default: tail_w = raw_b_bytes[311:256];
      endcase
      for (int unsigned k = 0; k < 7; k++) begin
        if (3'(k) < acc_n)
          acc[8*k +: 8] = tail_w[8*k +: 8];
      end
    end
  endtask

  // Four RAM words are 8 bytes each. A variable part-select of (i-8) can
  // address past a 64-bit word, so the byte index is narrowed to 3 bits.
  function automatic logic [7:0] play_byte(
      input logic [63:0] w0,
      input logic [63:0] w1,
      input logic [63:0] w2,
      input logic [63:0] w3,
      input int unsigned idx
  );
    logic [7:0] b0 [8];
    logic [7:0] b1 [8];
    logic [7:0] b2 [8];
    logic [7:0] b3 [8];
    logic [2:0] ix;
    for (int unsigned k = 0; k < 8; k++) begin
      b0[3'(k)] = w0[8*3'(k) +: 8];
      b1[3'(k)] = w1[8*3'(k) +: 8];
      b2[3'(k)] = w2[8*3'(k) +: 8];
      b3[3'(k)] = w3[8*3'(k) +: 8];
    end
    if (idx < 8) begin
      ix = 3'(idx);
      return b0[ix];
    end else if (idx < 16) begin
      ix = 3'(idx - 8);
      return b1[ix];
    end else if (idx < 24) begin
      ix = 3'(idx - 16);
      return b2[ix];
    end
    ix = 3'(idx - 24);
    return b3[ix];
  endfunction

  // Destination-byte-first merge of 0..7 acc bytes + 0..32 cap bytes into
  // a 40-byte frame. acc_n is only 3 bits so each byte is an 8:1 mux.
  function automatic logic [319:0] pack_acc_cap(
      input logic [55:0] acc,
      input logic [2:0]  acc_n,
      input logic [7:0]  cap [0:31],
      input logic [5:0]  cap_n
  );
    logic [7:0]   ab [8];
    logic [319:0] raw;
    for (int unsigned i = 0; i < 7; i++) ab[i] = acc[8*i +: 8];
    ab[7] = 8'h00;
    raw = '0;
    for (int unsigned k = 0; k < 40; k++) begin
      automatic logic [5:0] diff;
      diff = 6'(k) - {3'd0, acc_n};
      if ((k < 7) && (3'(k) < acc_n)) begin
        raw[8*k +: 8] = ab[3'(k)];
      end else if ((6'(k) >= {3'd0, acc_n}) && (diff < cap_n)) begin
        raw[8*k +: 8] = cap[diff[4:0]];
      end
    end
    return raw;
  endfunction

  // Bytes at addr are readable when capture wrote them on an earlier cycle.
  // An open frame only releases a full playback beat. A closed frame also
  // releases its short tail.
  function automatic logic live_words_ready(
      input logic [TLP_AW-1:0] addr,
      input logic [TLP_AW-1:0] wr,
      input logic [TLP_AW-1:0] base,
      input logic              closed,
      input logic [12:0]       len
  );
    logic [TLP_AW-1:0] have;
    logic [12:0]       at_b, left, need;
    have = wr - addr;
    if (!closed) begin
      live_words_ready = (have >= TLP_AW'(RX_PLAY_W));
    end else begin
      at_b = 13'(addr - base) * 13'd8;
      if (at_b >= len) begin
        live_words_ready = 1'b0;
      end else begin
        left = len - at_b;
        need = (left + 13'd7) >> 3;
        live_words_ready = (13'(have) >= need);
      end
    end
  endfunction

  always_ff @(posedge pclk_i) begin
    if (!rst_ni) begin
      tlp_use_hi_q <= 1'b0;
      tlp_use_c_q  <= 1'b0;
      tlp_use_d_q  <= 1'b0;
    end else if (tlp_rd_issue && live_q) begin
      logic [TLP_AW-1:0] have;
      have = tlp_wr_slot_q - rd_addr_q;
      tlp_use_hi_q <= (have > TLP_AW'(1));
      tlp_use_c_q  <= (have > TLP_AW'(2));
      tlp_use_d_q  <= (have > TLP_AW'(3));
    end else if (tlp_rd_issue) begin
      tlp_use_hi_q <= (RX_PLAY_W >= 2);
      tlp_use_c_q  <= (RX_PLAY_W >= 4);
      tlp_use_d_q  <= (RX_PLAY_W >= 4);
    end
  end

  always_comb begin
    logic [12:0] live_rem_b;
    logic [5:0]  live_n;
    logic        live_fin;
    live_rem_b = '0;
    live_n     = '0;
    live_fin   = 1'b0;
    rx_pkt_d         = rx_pkt_q;
    rx_body_d        = rx_body_q;
    rx_cnt_d         = rx_cnt_q;
    rx_err_pkt_d     = rx_err_pkt_q;
    dll_beat_valid_d = dll_beat_valid_q;
    dll_beat_d       = dll_beat_q;
    tlp_acc_d        = tlp_acc_q;
    tlp_acc_cnt_d    = tlp_acc_cnt_q;
    tlp_wr_slot_d    = tlp_wr_slot_q;
    tlp_base_d       = tlp_base_q;
    tlp_len_d        = tlp_len_q;
    tlp_tail_pend_d  = 1'b0;
    tlp_err_d        = tlp_err_q;
    tlp_null_d       = tlp_null_q;
    frame_push_null_d = 1'b0;
    rd_null_d        = rd_null_q;
    st_null_d        = 1'b0;
    frame_push_d     = 1'b0;
    frame_push_base_d = tlp_wr_slot_q;
    frame_push_len_d = tlp_len_q;
    frame_push_err_d = 1'b0;
    rd_ph_d          = rd_ph_q;
    rd_rem_d         = rd_rem_q;
    rd_sop_d         = rd_sop_q;
    rd_err_d         = rd_err_q;
    rd_addr_d        = rd_addr_q;
    rd_pop           = 1'b0;
    rd_words         = 3'd0;
    rd_drop          = '0;
    tlp_rd_issue     = 1'b0;
    live_d        = live_q;
    live_closed_d = live_closed_q;
    live_len_d    = live_len_q;
    live_sent_d   = live_sent_q;
    live_base_d   = live_base_q;
    dllp_park_d      = dllp_park_q;
    dllp_park_data_d = dllp_park_data_q;
    dllp_park_err_d  = dllp_park_err_q;
    dllp_park_ld     = 1'b0;
    st_valid_d       = 1'b0;
    st_start_d       = 1'b0;
    st_done_d        = 1'b0;
    st_err_d         = 1'b0;
    st_n_d           = 6'd0;
    st_data_d        = '0;
    st_open_d        = st_open_q;
    rx_tlp_cnt_d     = rx_tlp_cnt_q;
    carry_v_d        = carry_v_q;
    carry_n_d        = carry_n_q;
    carry_d          = carry_q;

    tlp_ram_we       = 1'b0;
    tlp_ram_waddr    = tlp_wr_slot_q;
    tlp_ram_wdata    = '0;
    tlp_ram_we2      = 1'b0;
    tlp_ram_waddr2   = tlp_wr_slot_q;
    tlp_ram_wdata2   = '0;
    tlp_ram_we3      = 1'b0;
    tlp_ram_waddr3   = tlp_wr_slot_q;
    tlp_ram_wdata3   = '0;
    tlp_ram_we4      = 1'b0;
    tlp_ram_waddr4   = tlp_wr_slot_q;
    tlp_ram_wdata4   = '0;

    if (dll_beat_valid_q && dll_rx_ready_i) dll_beat_valid_d = 1'b0;

    // Pending tail bytes (<8B) from a TLP whose END beat crossed an 8B boundary
    // write into slot >= 1 while RX_TLP_OUT reads slot 0.
    if (tlp_tail_pend_q) begin
      tlp_ram_we    = 1'b1;
      tlp_ram_waddr = tlp_wr_slot_q;
      tlp_ram_wdata = {8'd0, tlp_acc_q};
      tlp_wr_slot_d = tlp_wr_slot_q + 5'd1;
      tlp_acc_d     = '0;
      tlp_acc_cnt_d = 3'd0;
    end

    if (p0a_lanes_ok_q || (rx_pkt_q == RX_HOLD)) begin
      // 32-symbol padded views of dense P0a stream (0..p0a_cnt_q-1 have no holes;
      // token flags are already 0 at indices >= p0a_cnt_q).
      automatic logic [31:0] p0_end_w = '0;
      automatic logic [31:0] p0_edb_w = '0;
      automatic logic [63:0] p0_k_w   = '0;
      automatic logic [31:0] p0_nz_w  = '0;
      // Set when a packet ends mid-cycle and another starts after it.
      automatic logic        chain_go = 1'b0;
      automatic logic [7:0]  p0_data_w [0:63];
      for (int unsigned i = 0; i < 64; i++) p0_data_w[i] = 8'h00;
      for (int unsigned i = 0; i < NSYM; i++) begin
        p0_end_w[i]  = p0a_end_q[i];
        p0_edb_w[i]  = p0a_edb_q[i];
        p0_k_w[i]    = p0a_k_q[i];
        p0_nz_w[i]   = p0a_nz_q[i];
        p0_data_w[i] = p0a_data_q[i];
      end

      unique case (rx_pkt_q)
        RX_IDLE: begin
          if (p0a_lanes_ok_q) begin
            automatic logic        saw_sdp     = p0a_saw_sdp_q;
            automatic logic        saw_stp     = p0a_saw_stp_q;
            automatic logic [3:0]  c           = 4'd0;
            automatic logic [63:0] b           = '0;
            automatic logic [5:0]  cap_n       = 6'd0;
            automatic logic [7:0]  cap_b [0:31];
            automatic logic        err         = 1'b0;
            automatic logic        done        = 1'b0;
            automatic logic        nullified   = 1'b0;
            automatic logic [31:0] after_start = p0a_after_start_q;
            automatic logic [4:0]  start_idx   = p0a_start_idx_q;
            automatic logic [5:0]  base        = p0a_base_q;

            for (int unsigned i = 0; i < 32; i++) cap_b[i] = 8'h00;

            if (saw_sdp) begin
              automatic logic [5:0]  after_n = (p0a_cnt_q > base) ? (p0a_cnt_q - base) : 6'd0;
              automatic logic [2:0]  blim    = (after_n < 6'(RIVET_DLLP_WIRE_BYTES)) ?
                                               after_n[2:0] : 3'(RIVET_DLLP_WIRE_BYTES);
              automatic logic [5:0]  kb_m    = '0;
              automatic logic [7:0]  sb [6];
              // Direct 5-bit indexing by registered start_idx.
              for (int unsigned j = 0; j < 6; j++) begin
                automatic logic [7:0]  d_col [0:31];
                automatic logic [31:0] k_col;
                for (int unsigned p = 0; p < 32; p++) begin
                  d_col[p] = p0_data_w[p + j + 1];
                  k_col[p] = p0_k_w[p + j + 1];
                end
                sb[j]   = d_col[start_idx];
                kb_m[j] = (3'(j) < blim) && k_col[start_idx];
              end
              for (int unsigned j = 0; j < 6; j++) begin
                automatic logic [5:0] pref_m = (6'd1 << (j + 1)) - 6'd1;
                if ((3'(j) < blim) && ((kb_m & pref_m) == 6'd0))
                  b[8*j +: 8] = sb[j];
              end
              if (kb_m != 6'd0) begin
                automatic logic [5:0] kp = prio32({26'd0, kb_m});
                c    = {1'b0, kp[2:0]};
                err  = 1'b1;
                done = 1'b1;
              end else begin
                c = {1'b0, blim};
                if (after_n > 6'(RIVET_DLLP_WIRE_BYTES)) begin
                  automatic logic [31:0] tail_m = '0;
                  automatic logic [5:0]  tp;
                  for (int unsigned p = 7; p < 32; p++) begin
                    tail_m[p] = after_start[p - 6] && (6'(p) < p0a_cnt_q) &&
                                (p0_end_w[p] || p0_edb_w[p] || p0_k_w[p] || p0_nz_w[p]);
                  end
                  tp = prio32(tail_m);
                  if (tp[5]) begin
                    done      = 1'b1;
                    nullified = !p0_end_w[tp[4:0]] && p0_edb_w[tp[4:0]];
                    err       = !p0_end_w[tp[4:0]] && !p0_edb_w[tp[4:0]];
                  end
                end
              end
            end else if (saw_stp) begin
              automatic logic [31:0] term_m = '0;
              automatic logic [5:0]  tp;
              for (int unsigned p = 1; p < 32; p++) begin
                term_m[p] = after_start[p] && (p0_end_w[p] || p0_edb_w[p] || p0_k_w[p]);
              end
              tp = prio32(term_m);
              if (tp[5]) begin
                done      = 1'b1;
                nullified = !p0_end_w[tp[4:0]] && p0_edb_w[tp[4:0]];
                err       = !p0_end_w[tp[4:0]] && !p0_edb_w[tp[4:0]] && p0_k_w[tp[4:0]];
                cap_n     = {1'b0, tp[4:0]} - base;
              end else begin
                cap_n     = (p0a_cnt_q > base) ? (p0a_cnt_q - base) : 6'd0;
              end
              for (int unsigned i = 0; i < 32; i++) begin
                automatic logic [7:0] d_col [0:31];
                for (int unsigned p = 0; p < 32; p++)
                  d_col[p] = p0_data_w[p + i + 1];
                cap_b[i] = d_col[start_idx];
              end
            end

            if (saw_sdp) begin
              rx_body_d    = b;
              rx_cnt_d     = c;
              rx_err_pkt_d = err;
              if (done) begin
                // Always stage completed DLLPs through dllp_park_q so P0
                // capture stays decoupled from dll_beat_q and TLP playback.
                dllp_park_d      = 1'b1;
                dllp_park_data_d = b;
                dllp_park_err_d  = err | nullified;
                dllp_park_ld     = 1'b1;
                rx_pkt_d         = RX_IDLE;
                rx_cnt_d         = 4'd0;
              end else begin
                rx_pkt_d = RX_BODY;
              end
            end else if (saw_stp) begin
              st_valid_d   = 1'b1;
              st_start_d   = 1'b1;
              st_done_d    = done;
              st_err_d     = err | nullified;
              st_null_d    = nullified;
              st_n_d       = cap_n;
              for (int unsigned i = 0; i < 32; i++)
                st_data_d[8*i +: 8] = cap_b[i];
              rx_tlp_cnt_d = done ? 13'd0 : 13'(cap_n);
              rx_pkt_d     = done ? RX_IDLE : RX_TLP;
            end
          end
        end

        RX_BODY: begin
          if (p0a_lanes_ok_q) begin
            automatic logic [3:0]  c         = rx_cnt_q;
            automatic logic [63:0] b         = rx_body_q;
            automatic logic        err       = rx_err_pkt_q;
            automatic logic        done      = 1'b0;
            automatic logic        nullified = 1'b0;
            automatic logic [2:0]  rem_d     = (rx_cnt_q < 4'(RIVET_DLLP_WIRE_BYTES)) ?
                                               3'(4'(RIVET_DLLP_WIRE_BYTES) - rx_cnt_q) : 3'd0;
            automatic logic [2:0]  blim      = (p0a_cnt_q < {3'd0, rem_d}) ? p0a_cnt_q[2:0] : rem_d;
            automatic logic [5:0]  kb_m      = '0;
            automatic logic [2:0]  take_b;

            for (int unsigned j = 0; j < 6; j++)
              kb_m[j] = (3'(j) < blim) && p0_k_w[j];

            if (kb_m != 6'd0) begin
              automatic logic [5:0] kp = prio32({26'd0, kb_m});
              take_b = kp[2:0];
              err    = 1'b1;
              done   = 1'b1;
            end else begin
              take_b = blim;
            end

            for (int unsigned k = 0; k < 6; k++) begin
              if ((4'(k) >= rx_cnt_q) && ((4'(k) - rx_cnt_q) < {1'b0, take_b})) begin
                automatic logic [3:0] diff = 4'(k) - rx_cnt_q;
                b[8*k +: 8] = p0_data_w[{3'd0, diff[2:0]}];
              end
            end
            c = rx_cnt_q + {1'b0, take_b};

            if (!done && (p0a_cnt_q > {3'd0, rem_d})) begin
              automatic logic [31:0] tail_m = '0;
              automatic logic [5:0]  tp;
              for (int unsigned p = 0; p < 32; p++) begin
                tail_m[p] = (6'(p) >= {3'd0, rem_d}) && (6'(p) < p0a_cnt_q) &&
                            (p0_end_w[p] || p0_edb_w[p] || p0_k_w[p] || p0_nz_w[p]);
              end
              tp = prio32(tail_m);
              if (tp[5]) begin
                done      = 1'b1;
                nullified = !p0_end_w[tp[4:0]] && p0_edb_w[tp[4:0]];
                if (!p0_end_w[tp[4:0]] && !p0_edb_w[tp[4:0]])
                  err = 1'b1;
                if (p0_end_w[tp[4:0]] &&
                    (p0a_saw_stp_q || p0a_saw_sdp_q) && (p0a_start_idx_q > tp[4:0]))
                  chain_go = 1'b1;
              end
            end

            rx_body_d    = b;
            rx_cnt_d     = c;
            rx_err_pkt_d = err;

            if (done) begin
              dllp_park_d      = 1'b1;
              dllp_park_data_d = b;
              dllp_park_err_d  = err | nullified;
              dllp_park_ld     = 1'b1;
              rx_pkt_d         = RX_IDLE;
              rx_cnt_d         = 4'd0;
            end
          end
        end

        RX_HOLD: begin
          if (dll_rx_ready_i) begin
            dll_beat_d.data     = rx_body_q;
            dll_beat_d.keep     = 8'hFF;
            dll_beat_d.sop      = 1'b1;
            dll_beat_d.eop      = 1'b1;
            dll_beat_d.err      = rx_err_pkt_q;
            dll_beat_d.pkt_type = RIVET_MAC_PKT_DLLP;
            dll_beat_valid_d    = 1'b1;
            rx_pkt_d            = RX_IDLE;
            rx_cnt_d            = 4'd0;
          end
        end

        RX_TLP: begin
          if (p0a_lanes_ok_q) begin
            automatic logic [5:0]   cap_n     = 6'd0;
            automatic logic [13:0]  new_cnt;
            automatic logic         len_ovf;
            automatic logic         err       = 1'b0;
            automatic logic         done      = 1'b0;
            automatic logic         nullified = 1'b0;
            automatic logic [31:0]  term_m    = '0;
            automatic logic [5:0]   tp;

            for (int unsigned p = 0; p < 32; p++)
              term_m[p] = p0_end_w[p] || p0_edb_w[p] || p0_k_w[p];
            tp = prio32(term_m);
            if (tp[5]) begin
              done      = 1'b1;
              nullified = !p0_end_w[tp[4:0]] && p0_edb_w[tp[4:0]];
              if (!p0_end_w[tp[4:0]] && !p0_edb_w[tp[4:0]] && p0_k_w[tp[4:0]])
                err = 1'b1;
              if ((p0_end_w[tp[4:0]] || p0_edb_w[tp[4:0]]) &&
                  (p0a_saw_stp_q || p0a_saw_sdp_q) && (p0a_start_idx_q > tp[4:0]))
                chain_go = 1'b1;
              cap_n     = {1'b0, tp[4:0]};
            end else begin
              cap_n     = p0a_cnt_q;
            end

            new_cnt = {1'b0, rx_tlp_cnt_q} + 14'(cap_n);
            len_ovf = (new_cnt > 14'(TLP_FRAME_MAX)) || used_hi_q;

            st_valid_d   = 1'b1;
            st_start_d   = 1'b0;
            st_done_d    = done | len_ovf;
            st_err_d     = err | nullified | len_ovf;
            st_null_d    = nullified;
            st_n_d       = cap_n;
            for (int unsigned i = 0; i < 32; i++)
              st_data_d[8*i +: 8] = p0_data_w[i];
            if (carry_v_q) begin
              // First bytes of this TLP arrived with the previous packet's END.
              st_start_d = 1'b1;
              st_n_d     = carry_n_q + cap_n;
              for (int unsigned i = 0; i < 32; i++) begin
                if (6'(i) < carry_n_q)
                  st_data_d[8*i +: 8] = (i < 8) ? carry_q[8*(i % 8) +: 8] : 8'h00;
                else
                  st_data_d[8*i +: 8] = p0_data_w[i - int'(carry_n_q)];
              end
              carry_v_d = 1'b0;
            end
            rx_tlp_cnt_d = (done || len_ovf) ? 13'd0 : new_cnt[12:0];
            rx_pkt_d     = (done || len_ovf) ? RX_IDLE : RX_TLP;
          end
        end

        RX_TLP_OUT: rx_pkt_d = RX_IDLE;

        default: rx_pkt_d = RX_IDLE;
      endcase

      if (chain_go) begin
        automatic logic [4:0] si      = p0a_start_idx_q;
        automatic logic [5:0] after_n = (p0a_cnt_q > p0a_base_q) ? (p0a_cnt_q - p0a_base_q) : 6'd0;
        if (p0a_saw_stp_q) begin
          carry_v_d = 1'b1;
          carry_n_d = after_n;
          carry_d   = '0;
          for (int unsigned j = 0; j < 8; j++)
            if (6'(j) < after_n) carry_d[8*j +: 8] = p0_data_w[int'(si) + j + 1];
          rx_tlp_cnt_d = 13'(after_n);
          rx_pkt_d     = RX_TLP;
        end else begin
          automatic logic [63:0] b    = '0;
          automatic logic [2:0]  blim = (after_n < 6'(RIVET_DLLP_WIRE_BYTES)) ?
                                        after_n[2:0] : 3'(RIVET_DLLP_WIRE_BYTES);
          for (int unsigned j = 0; j < 6; j++)
            if (3'(j) < blim) b[8*j +: 8] = p0_data_w[int'(si) + j + 1];
          rx_body_d    = b;
          rx_cnt_d     = {1'b0, blim};
          rx_err_pkt_d = 1'b0;
          rx_pkt_d     = RX_BODY;
        end
      end
    end

    // Stage P1: pack captured TLP chunk, write full words to BRAM, and push
    // finished frames. Pipelined 1 cycle after P0 framing decode.
    if (st_valid_q) begin
      if (st_start_q) begin
        automatic logic [TLP_AW-1:0] slot;
        automatic logic [TLP_AW-1:0] base_s;
        automatic logic [319:0]      raw_b;
        automatic logic [55:0]       acc;
        automatic logic [2:0]        acc_n;
        automatic int unsigned       nport;
        automatic logic              overflow;
        nport  = tlp_tail_pend_q ? 1 : 0;
        base_s = tlp_tail_pend_q ? (tlp_wr_slot_q + TLP_AW'(1)) : tlp_wr_slot_q;
        slot   = base_s;
        raw_b  = '0;
        for (int unsigned i = 0; i < 32; i++)
          if (6'(i) < st_n_q)
            raw_b[8*i +: 8] = st_data_q[8*i +: 8];
        rx_store(raw_b, int'(st_n_q), slot, acc, acc_n, nport, overflow);
        tlp_base_d    = base_s;
        tlp_wr_slot_d = slot;
        tlp_len_d     = 13'(st_n_q);
        tlp_err_d     = st_err_q | overflow |
                        (st_done_q && (st_n_q == 6'd0)) | used_hi_q;
        tlp_null_d    = st_null_q;
        if (st_done_q) begin
          if (!tlp_err_d && (acc_n != 3'd0)) begin
            tlp_acc_d       = acc;
            tlp_acc_cnt_d   = acc_n;
            tlp_tail_pend_d = 1'b1;
          end else begin
            tlp_acc_d     = '0;
            tlp_acc_cnt_d = 3'd0;
          end
          frame_push_d      = 1'b1;
          frame_push_base_d = base_s;
          frame_push_len_d  = 13'(st_n_q);
          frame_push_null_d = tlp_null_d;
          frame_push_err_d  = tlp_err_d;
          st_open_d         = 1'b0;
        end else begin
          tlp_acc_d     = acc;
          tlp_acc_cnt_d = acc_n;
          st_open_d     = 1'b1;
        end
      end else begin
        automatic logic [7:0]        cap_b [0:31];
        automatic logic [319:0]      raw_b;
        automatic logic [13:0]       new_len;
        automatic logic              len_ovf;
        automatic logic              done_c;
        automatic logic [TLP_AW-1:0] slot;
        automatic logic [55:0]       acc;
        automatic logic [2:0]        acc_n;
        automatic int unsigned       nport;
        automatic logic              overflow;
        automatic int unsigned       nbytes;
        for (int unsigned i = 0; i < 32; i++)
          cap_b[i] = st_data_q[8*i +: 8];
        new_len   = {1'b0, tlp_len_q} + 14'(st_n_q);
        len_ovf   = (new_len > 14'(TLP_FRAME_MAX)) || used_hi_q;
        done_c    = st_done_q | len_ovf;
        raw_b     = pack_acc_cap(tlp_acc_q, tlp_acc_cnt_q, cap_b, st_n_q);
        tlp_len_d = len_ovf ? 13'(TLP_FRAME_MAX) : new_len[12:0];
        tlp_err_d = tlp_err_q | st_err_q | len_ovf |
                    (done_c && (new_len == 14'd0));
        tlp_null_d = st_null_q;
        nport  = 0;
        slot   = tlp_wr_slot_q;
        nbytes = int'(tlp_acc_cnt_q) + int'(st_n_q);
        rx_store(raw_b, nbytes, slot, acc, acc_n, nport, overflow);
        tlp_wr_slot_d = slot;
        if (overflow)
          tlp_err_d = 1'b1;
        if (done_c) begin
          if (!tlp_err_d && (acc_n != 3'd0)) begin
            tlp_acc_d       = acc;
            tlp_acc_cnt_d   = acc_n;
            tlp_tail_pend_d = 1'b1;
          end else begin
            tlp_acc_d     = '0;
            tlp_acc_cnt_d = 3'd0;
          end
          if (RX_CUT && live_q && !live_closed_q) begin
            live_closed_d = 1'b1;
            live_len_d    = tlp_len_d;
            if (tlp_err_d) begin
              rd_err_d  = 1'b1;
              rd_null_d = tlp_null_d;
            end
          end else begin
            frame_push_d      = 1'b1;
            frame_push_base_d = tlp_base_q;
            frame_push_len_d  = tlp_len_d;
            frame_push_null_d = tlp_null_d;
            frame_push_err_d  = tlp_err_d;
          end
          st_open_d = 1'b0;
        end else begin
          tlp_acc_d     = acc;
          tlp_acc_cnt_d = acc_n;
          st_open_d     = 1'b1;
        end
      end
    end

    // Parked DLLP goes out ahead of TLP playback. Capture never writes
    // dll_beat_d when dllp_park_q is set or rd_ph_q != 0, so playback only
    // checks registered slot occupancy (no combinational path from capture).
    if (dllp_park_q && !(dll_beat_valid_q && !dll_rx_ready_i)) begin
      dll_beat_d            = '0;
      dll_beat_d.data       = dllp_park_data_q;
      dll_beat_d.keep       = 8'hFF;
      dll_beat_d.sop        = 1'b1;
      dll_beat_d.eop        = 1'b1;
      dll_beat_d.err        = dllp_park_err_q;
      dll_beat_d.pkt_type   = RIVET_MAC_PKT_DLLP;
      dll_beat_valid_d      = 1'b1;
      if (!dllp_park_ld)
        dllp_park_d = 1'b0;
    end

    // Playback is independent of capture so the next frame can land while
    // the previous one is still moving toward the DLL.
    if (rd_ph_q == 2'd0) begin
      if (q_count_q != 5'd0) begin
        rd_addr_d    = q_base[q_rptr_q[3:0]];
        rd_rem_d     = q_len[q_rptr_q[3:0]];
        rd_err_d     = q_err[q_rptr_q[3:0]];
        rd_null_d    = q_null[q_rptr_q[3:0]];
        rd_sop_d     = 1'b1;
        rd_ph_d      = 2'd1;
        rd_pop       = 1'b1;
      end
    end else if (rd_ph_q == 2'd1) begin
      if (rd_err_q) begin
        if (!(dll_beat_valid_q && !dll_rx_ready_i) && !dllp_park_q) begin
          dll_beat_d            = '0;
          dll_beat_d.pkt_type   = RIVET_MAC_PKT_TLP;
          dll_beat_d.sop        = 1'b1;
          dll_beat_d.eop        = 1'b1;
          dll_beat_d.err        = 1'b1;
          dll_beat_d.nullified  = rd_null_q;
          dll_beat_d.keep       = 8'hFF;
          dll_beat_valid_d      = 1'b1;
          rd_ph_d               = 2'd0;
          rd_drop               = 12'((rd_rem_q + 13'd7) >> 3);
        end
      end else if (live_q && !live_words_ready(rd_addr_q, tlp_wr_slot_q,
                                              live_base_q, live_closed_q,
                                              live_len_q)) begin
        if (live_closed_q && (live_rem_q == 13'd0)) begin
          live_d        = 1'b0;
          live_closed_d = 1'b0;
          live_sent_d   = '0;
          rd_ph_d       = 2'd0;
        end else begin
          rd_ph_d = 2'd1;
        end
      end else begin
        tlp_rd_issue = 1'b1;
        rd_addr_d    = rd_addr_q + 11'(RX_PLAY_W);
        rd_ph_d      = 2'd2;
      end
    end else if (live_q && !(dll_beat_valid_q && !dll_rx_ready_i) && !dllp_park_q) begin
      if (rd_err_q) begin
        dll_beat_d            = '0;
        dll_beat_d.pkt_type   = RIVET_MAC_PKT_TLP;
        dll_beat_d.sop        = 1'b1;
        dll_beat_d.eop        = 1'b1;
        dll_beat_d.err        = 1'b1;
        dll_beat_d.nullified  = rd_null_q;
        dll_beat_d.keep       = 8'hFF;
        dll_beat_valid_d      = 1'b1;
        live_d                = 1'b0;
        live_closed_d         = 1'b0;
        live_sent_d           = '0;
        rd_ph_d               = 2'd0;
      end else begin
        live_rem_b = live_closed_q ? live_rem_q : 13'(RX_PLAY_B);
        if (live_rem_b != 13'd0) begin
          live_n = (live_rem_b >= 13'(RX_PLAY_B)) ? 6'(RX_PLAY_B) : live_rem_b[5:0];
          live_fin = live_closed_q && (live_rem_b <= 13'(live_n));
          dll_beat_d          = '0;
          dll_beat_d.pkt_type = RIVET_MAC_PKT_TLP;
          dll_beat_d.sop      = rd_sop_q;
          for (int unsigned i = 0; i < 32; i++) begin
            if (6'(i) < live_n) begin
              dll_beat_d.data[8*5'(i) +: 8] = play_byte(
                  tlp_ram_rd_q, tlp_ram_rd_hi_q, tlp_ram_rd_c_q, tlp_ram_rd_d_q, i);
              dll_beat_d.keep[i] = 1'b1;
            end
          end
          dll_beat_d.eop   = live_fin;
          dll_beat_d.err   = 1'b0;
          dll_beat_valid_d = 1'b1;
          rd_sop_d         = 1'b0;
          live_sent_d      = live_sent_q + 13'(live_n);
          rd_words         = 3'd1;
          if (live_n > 6'd8)
            rd_words = 3'd2;
          if (live_n > 6'd16)
            rd_words = 3'd3;
          if (live_n > 6'd24)
            rd_words = 3'd4;
          if (live_fin) begin
            live_d        = 1'b0;
            live_closed_d = 1'b0;
            live_sent_d   = '0;
            rd_ph_d       = 2'd0;
            rd_rem_d      = 13'd0;
          end else if (!live_words_ready(rd_addr_q, tlp_wr_slot_q, live_base_q,
                                         live_closed_q, live_len_q)) begin
            rd_ph_d = 2'd1;
          end else begin
            rd_addr_d    = rd_addr_q + 11'(rd_words);
            tlp_rd_issue = 1'b1;
            rd_ph_d      = 2'd2;
          end
        end else begin
          live_d        = 1'b0;
          live_closed_d = 1'b0;
          rd_ph_d       = 2'd0;
        end
      end
    end else if (!(dll_beat_valid_q && !dll_rx_ready_i) && !dllp_park_q) begin
      if (rd_rem_q != 13'd0) begin
        automatic logic [5:0] n;
        automatic logic [5:0] nmax;
        nmax = 6'(RX_PLAY_B);
        n = (rd_rem_q >= 13'(nmax)) ? nmax : rd_rem_q[5:0];
        dll_beat_d          = '0;
        dll_beat_d.pkt_type = RIVET_MAC_PKT_TLP;
        dll_beat_d.sop      = rd_sop_q;
        for (int unsigned i = 0; i < 32; i++) begin
          if (6'(i) < n) begin
            dll_beat_d.data[8*5'(i) +: 8] = play_byte(
                tlp_ram_rd_q, tlp_ram_rd_hi_q, tlp_ram_rd_c_q, tlp_ram_rd_d_q, i);
            dll_beat_d.keep[i] = 1'b1;
          end
        end
        dll_beat_d.eop   = (rd_rem_q <= 13'(n));
        dll_beat_d.err   = 1'b0;
        dll_beat_valid_d = 1'b1;
        rd_sop_d         = 1'b0;
        rd_words         = 3'd1;
        if (n > 6'd8)
          rd_words = 3'd2;
        if (n > 6'd16)
          rd_words = 3'd3;
        if (n > 6'd24)
          rd_words = 3'd4;
        if (rd_rem_q <= 13'(n)) begin
          rd_rem_d = 13'd0;
          rd_ph_d  = 2'd0;
        end else begin
          rd_rem_d     = rd_rem_q - 13'(n);
          rd_addr_d    = rd_addr_q + 11'(rd_words);
          tlp_rd_issue = 1'b1;
        end
      end else begin
        rd_ph_d = 2'd0;
      end
    end

    // Start cut-through only while capture is still open. The end-of-packet
    // cycle pushes the frame instead, so a short TLP is unchanged.
    if (RX_CUT && !live_d && (rd_ph_q == 2'd0) && (rd_ph_d == 2'd0) &&
        (q_count_q == 5'd0) && st_open_q && !(st_valid_q && st_done_q) &&
        !tlp_err_q &&
        ((tlp_wr_slot_q - tlp_base_q) >= TLP_AW'(RX_PLAY_W))) begin
      live_d        = 1'b1;
      live_closed_d = 1'b0;
      live_len_d    = '0;
      live_sent_d   = '0;
      live_base_d   = tlp_base_q;
      rd_addr_d     = tlp_base_q;
      rd_sop_d      = 1'b1;
      rd_err_d      = 1'b0;
      rd_ph_d       = 2'd1;
      rd_rem_d      = 13'd1;
    end
  end

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rx_pkt_q         <= RX_IDLE;
      rx_body_q        <= '0;
      rx_cnt_q         <= '0;
      rx_err_pkt_q     <= 1'b0;
      dll_beat_valid_q <= 1'b0;
      dll_beat_q       <= '0;
      tlp_acc_q        <= '0;
      tlp_acc_cnt_q    <= '0;
      tlp_wr_slot_q    <= '0;
      tlp_base_q       <= '0;
      tlp_len_q        <= '0;
      tlp_tail_pend_q  <= 1'b0;
      tlp_err_q        <= 1'b0;
      tlp_null_q       <= 1'b0;
      q_wptr_q         <= '0;
      q_rptr_q         <= '0;
      q_count_q        <= '0;
      rd_ph_q          <= '0;
      rd_rem_q         <= '0;
      rd_sop_q         <= 1'b0;
      rd_err_q         <= 1'b0;
      rd_null_q        <= 1'b0;
      rd_addr_q        <= '0;
      used_q           <= '0;
      live_q           <= 1'b0;
      live_closed_q    <= 1'b0;
      live_len_q       <= '0;
      live_sent_q      <= '0;
      live_rem_q       <= '0;
      live_base_q      <= '0;
      dllp_park_q      <= 1'b0;
      dllp_park_data_q <= '0;
      dllp_park_err_q  <= 1'b0;
      st_valid_q       <= 1'b0;
      st_start_q       <= 1'b0;
      st_done_q        <= 1'b0;
      st_err_q         <= 1'b0;
      st_null_q        <= 1'b0;
      st_n_q           <= '0;
      st_data_q        <= '0;
      st_open_q        <= 1'b0;
      rx_tlp_cnt_q     <= '0;
      carry_v_q        <= 1'b0;
      carry_n_q        <= '0;
      carry_q          <= '0;
      used_hi_q        <= 1'b0;
    end else begin
      logic [2:0]  wr_cnt;
      logic [12:0] sub_cnt;
      logic [13:0] used_sum;
      rx_pkt_q         <= rx_pkt_d;
      rx_body_q        <= rx_body_d;
      rx_cnt_q         <= rx_cnt_d;
      rx_err_pkt_q     <= rx_err_pkt_d;
      dll_beat_valid_q <= dll_beat_valid_d;
      dll_beat_q       <= dll_beat_d;
      tlp_acc_q        <= tlp_acc_d;
      tlp_acc_cnt_q    <= tlp_acc_cnt_d;
      tlp_wr_slot_q    <= tlp_wr_slot_d;
      tlp_base_q       <= tlp_base_d;
      tlp_len_q        <= tlp_len_d;
      tlp_tail_pend_q  <= tlp_tail_pend_d;
      tlp_err_q        <= tlp_err_d;
      tlp_null_q       <= tlp_null_d;
      rd_ph_q          <= rd_ph_d;
      rd_rem_q         <= rd_rem_d;
      rd_sop_q         <= rd_sop_d;
      rd_err_q         <= rd_err_d;
      rd_null_q        <= rd_null_d;
      rd_addr_q        <= rd_addr_d;
      live_q           <= live_d;
      live_closed_q    <= live_closed_d;
      live_len_q       <= live_len_d;
      live_sent_q      <= live_sent_d;
      live_rem_q       <= (live_len_d > live_sent_d) ? (live_len_d - live_sent_d) : 13'd0;
      live_base_q      <= live_base_d;
      dllp_park_q      <= dllp_park_d;
      dllp_park_data_q <= dllp_park_data_d;
      dllp_park_err_q  <= dllp_park_err_d;
      st_valid_q       <= st_valid_d;
      st_start_q       <= st_start_d;
      st_done_q        <= st_done_d;
      st_err_q         <= st_err_d;
      st_null_q        <= st_null_d;
      st_n_q           <= st_n_d;
      st_data_q        <= st_data_d;
      st_open_q        <= st_open_d;
      rx_tlp_cnt_q     <= rx_tlp_cnt_d;
      carry_v_q        <= carry_v_d;
      carry_n_q        <= carry_n_d;
      carry_q          <= carry_d;
      used_hi_q        <= (used_q > 13'd3600);
      if (frame_push_d && (q_count_q < 5'(TLP_Q))) begin
        q_base[q_wptr_q[3:0]] <= frame_push_base_d;
        q_len[q_wptr_q[3:0]]  <= frame_push_len_d;
        q_err[q_wptr_q[3:0]]  <= frame_push_err_d;
        q_null[q_wptr_q[3:0]] <= frame_push_null_d;
        q_wptr_q              <= q_wptr_q + 5'd1;
      end
      if (rd_pop && (q_count_q != 5'd0))
        q_rptr_q <= q_rptr_q + 5'd1;
      case ({frame_push_d && (q_count_q < 5'(TLP_Q)), rd_pop && (q_count_q != 5'd0)})
        2'b10:   q_count_q <= q_count_q + 5'd1;
        2'b01:   q_count_q <= q_count_q - 5'd1;
        default: q_count_q <= q_count_q;
      endcase
      wr_cnt   = {2'd0, tlp_ram_we} + {2'd0, tlp_ram_we2} +
                 {2'd0, tlp_ram_we3} + {2'd0, tlp_ram_we4};
      sub_cnt  = (rd_drop != 12'd0) ? {1'b0, rd_drop} : {10'd0, rd_words};
      used_sum = {1'b0, used_q} + {11'd0, wr_cnt};
      used_q  <= ({1'b0, sub_cnt} >= used_sum) ? 13'd0 : (used_sum[12:0] - sub_cnt);
    end
  end

  assign dll_rx_beat_o  = dll_beat_q;
  assign dll_rx_valid_o = dll_beat_valid_q;
  end

endmodule : rivet_mac_os_rx

// Packet receiver for the 128b/130b data stream (Base 4.0, 4.2.2.3).
//
// The stream comes in as DWs; at every rate and width here one beat is a
// whole number of them. A token starts on a DW, so one beat can hold the end
// of a TLP, whole DLLPs and TLPs, and the start of another TLP.
//
//   in  -> n: raw beat, tokens decoded
//   n   -> h: for every DW, which later DWs would start a token
//   h   -> k: walk the beat from the open packet's end, tag TLP DWs
//   k   -> w: pack tagged DWs into the banks of a circular RAM
//   RAM -> win -> beat: cut frames at their end tag for the DLL
//
// A TLP is stored from its STP token on: bytes 2 and 3 of the token are the
// sequence number, which the DLL wants in front of the TLP. DLLPs go through
// a queue of their own and pass waiting TLPs.
//
// A framing error stops the walk until the next ordered set and is reported,
// which sends the LTSSM to Recovery.
module rivet_mac_rx_blk #(
  parameter int unsigned NDW    = 4,      // DWs per full beat, 4 or 8
  parameter int unsigned RAM_DW = 8192    // power of two
) (
  input  logic              clk_i,
  input  logic              rst_ni,
  input  logic              en_i,         // block rate
  input  logic              valid_i,
  input  logic              os_i,         // ordered-set block
  input  logic [3:0]        ndw_i,        // DWs in this beat: 1, 2, 4, or 8
  input  logic [32*NDW-1:0] data_i,
  output logic              frame_err_o,

  output rivet_pkg::rivet_dll_mac_rx_beat_t beat_o,
  output logic                              beat_valid_o,
  input  logic                              beat_ready_i
);
  import rivet_pkg::*;

  localparam int unsigned IW   = $clog2(NDW);
  localparam int unsigned AW   = $clog2(RAM_DW);
  localparam int unsigned RW   = AW - IW;
  localparam int unsigned NDL  = NDW / 2;           // DLLPs that can end in a beat
  localparam int unsigned DLQ  = 32;                // DLLP queue
  localparam int unsigned DQW  = $clog2(DLQ);
  localparam int unsigned WIN  = 4 * NDW;
  localparam int unsigned WW   = $clog2(WIN + 1);
  localparam int unsigned HIGH = RAM_DW - 1032 - 8 * NDW;

`ifndef SYNTHESIS
  initial begin
    if (!((NDW == 4) || (NDW == 8)))
      $error("rivet_mac_rx_blk: NDW must be 4 or 8 (got %0d)", NDW);
    if (RAM_DW < 4096)
      $error("rivet_mac_rx_blk: RAM_DW %0d is less than three full TLPs", RAM_DW);
  end
`endif

  // ---- n: one beat, tokens decoded --------------------------------------
  logic              n_v_q, n_os_q;
  logic [3:0]        n_cnt_q;
  logic [32*NDW-1:0] n_d_q;
  logic [NDW-1:0]    n_idl_q, n_sdp_q, n_eds_q, n_edb_q, n_stp_q;
  logic [10:0]       n_len_q [NDW];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      n_v_q   <= 1'b0;
      n_os_q  <= 1'b0;
      n_cnt_q <= '0;
      n_d_q   <= '0;
      n_idl_q <= '0;
      n_sdp_q <= '0;
      n_eds_q <= '0;
      n_edb_q <= '0;
      n_stp_q <= '0;
      for (int unsigned i = 0; i < NDW; i++) n_len_q[i] <= '0;
    end else begin
      n_v_q   <= en_i && valid_i;
      n_os_q  <= os_i;
      n_cnt_q <= ndw_i;
      n_d_q   <= data_i;
      for (int unsigned i = 0; i < NDW; i++) begin
        automatic logic [31:0] d = data_i[32*i +: 32];
        automatic logic [10:0] l = {d[14:8], d[7:4]};
        n_len_q[i] <= l;
        n_idl_q[i] <= (d == 32'h0);
        n_sdp_q[i] <= (d[15:0] == RIVET_TOK_SDP);
        n_eds_q[i] <= (d == RIVET_TOK_EDS);
        n_edb_q[i] <= (d == RIVET_TOK_EDB);
        n_stp_q[i] <= (d[3:0] == 4'hF) && ({d[15], d[23:20]} == rivet_stp_check(l)) &&
                      (l >= RIVET_STP_MIN_DW) && (l <= RIVET_STP_MAX_DW);
      end
    end
  end

  // ---- h: the beat waits here for the first DW after it (EDB) -----------
  logic              h_v_q, h_os_q;
  logic [3:0]        h_cnt_q;
  logic [32*NDW-1:0] h_d_q;
  logic [NDW-1:0]    h_sdp_q, h_eds_q, h_edb_q, h_stp_q, h_bad_q;
  logic [NDW-1:0]    h_reach_q [NDW];   // [c][i]: a token at c makes i a token start
  logic [NDW-1:0]    h_cov_q   [NDW];   // [j][i]: a TLP starting at j covers i
  logic [NDW-1:0]    h_end_q   [NDW];   // [j][i]: and ends there
  logic [NDW-1:0]    h_spill_q;         // a TLP starting at j runs past the beat
  logic [10:0]       h_rem_q   [NDW];   // DWs of it after the beat
  logic              go;                // process h: the beat behind it is known

  assign go = h_v_q && n_v_q;

  logic [NDW-1:0] nx [NDW];
  logic [NDW-1:0] reach_c [NDW];
  always_comb begin
    for (int unsigned j = 0; j < NDW; j++) begin
      nx[j] = '0;
      for (int unsigned i = j + 1; i < NDW; i++) begin
        if (n_stp_q[j])      nx[j][i] = (n_len_q[j] == 11'(i - j));
        else if (n_sdp_q[j]) nx[j][i] = (i == j + 2);
        else                 nx[j][i] = (i == j + 1);
      end
    end
    for (int unsigned c = 0; c < NDW; c++) begin
      reach_c[c]    = '0;
      reach_c[c][c] = 1'b1;
      for (int unsigned i = c + 1; i < NDW; i++)
        for (int unsigned j = c; j < i; j++)
          if (reach_c[c][j] && nx[j][i]) reach_c[c][i] = 1'b1;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      h_v_q     <= 1'b0;
      h_os_q    <= 1'b0;
      h_cnt_q   <= '0;
      h_d_q     <= '0;
      h_sdp_q   <= '0;
      h_eds_q   <= '0;
      h_edb_q   <= '0;
      h_stp_q   <= '0;
      h_bad_q   <= '0;
      h_spill_q <= '0;
      for (int unsigned j = 0; j < NDW; j++) begin
        h_reach_q[j] <= '0;
        h_cov_q[j]   <= '0;
        h_end_q[j]   <= '0;
        h_rem_q[j]   <= '0;
      end
    end else if (!en_i) begin
      h_v_q <= 1'b0;
    end else if (n_v_q) begin
      h_v_q   <= 1'b1;
      h_os_q  <= n_os_q;
      h_cnt_q <= n_cnt_q;
      h_d_q   <= n_d_q;
      h_sdp_q <= n_sdp_q;
      h_eds_q <= n_eds_q;
      h_edb_q <= n_edb_q;
      h_stp_q <= n_stp_q;
      for (int unsigned j = 0; j < NDW; j++) begin
        automatic logic [3:0] left = n_cnt_q - 4'(j);   // DWs from j to the end
        // An EDS is the last DW of its block, so of its beat.
        h_bad_q[j]   <= !(n_idl_q[j] || n_sdp_q[j] || n_edb_q[j] || n_stp_q[j] ||
                          (n_eds_q[j] && (4'(j) == (n_cnt_q - 4'd1))));
        h_reach_q[j] <= reach_c[j];
        h_spill_q[j] <= (n_len_q[j] > 11'(left));
        h_rem_q[j]   <= n_len_q[j] - 11'(left);
        for (int unsigned i = 0; i < NDW; i++) begin
          h_cov_q[j][i] <= (i >= j) && (n_len_q[j] >  11'(i - j));
          h_end_q[j][i] <= (i >= j) && (n_len_q[j] == 11'(i - j + 1));
        end
      end
    end
  end

  // ---- walk -------------------------------------------------------------
  logic [10:0]    left_q;      // DWs still to come of the open TLP
  logic [NDW:0]   left_oh_q;   // left_q == index, for index <= NDW
  logic           left_big_q;  // left_q > NDW
  logic           drop_q;      // the open TLP is not stored: no room
  logic           dl_q;        // the second DW of a DLLP comes next
  logic [15:0]    dl_lo_q;
  logic           tend_q;      // the last DW ended a TLP: EDB may follow
  logic           eds_q;       // the last DW was EDS: an ordered set follows
  logic           data_q;      // in a data stream
  logic           dead_q;      // framing error: wait for an ordered set
  logic           full_q;

  logic [NDW-1:0] in_beat, first, start, alive, badst, carry_c, keep, eop, null_c;
  logic [NDW-1:0] tlp_end, dl_end;
  logic [NDW-1:0] tok_keep, tok_err;
  logic           fbad;
  logic           stp_spill;
  logic [10:0]    stp_rem;

  always_comb begin
    for (int unsigned i = 0; i < NDW; i++) begin
      in_beat[i] = (4'(i) < h_cnt_q);
      carry_c[i] = left_big_q;
      for (int unsigned k = i + 1; k <= NDW; k++)
        if (left_oh_q[k]) carry_c[i] = 1'b1;
    end
    first = left_oh_q[NDW-1:0];
    if (dl_q) first = NDW'(2);
    start = '0;
    for (int unsigned c = 0; c < NDW; c++)
      if (first[c]) start = start | h_reach_q[c];
    start = start & in_beat;

    tlp_end = left_oh_q[NDW:1] & in_beat;
    for (int unsigned j = 0; j < NDW; j++)
      if (start[j] && h_stp_q[j]) tlp_end = tlp_end | (h_end_q[j] & in_beat);
    for (int unsigned i = 0; i < NDW; i++) begin
      badst[i] = start[i] &&
                 (h_bad_q[i] ||
                  (h_edb_q[i] && !((i == 0) ? tend_q : tlp_end[(i == 0) ? 0 : (i - 1)])));
    end
    fbad = 1'b0;
    for (int unsigned i = 0; i < NDW; i++) begin
      if (badst[i]) fbad = 1'b1;
      alive[i] = !fbad;
    end
    if (dead_q || eds_q) alive = '0;

    // Stored DWs. With the RAM nearly full a TLP is cut to its token, marked
    // bad: the DLL answers with a Nak.
    keep     = drop_q ? '0 : carry_c;
    tok_keep = '0;
    tok_err  = '0;
    for (int unsigned j = 0; j < NDW; j++) begin
      if (start[j] && h_stp_q[j]) begin
        if (full_q) begin
          tok_keep[j] = 1'b1;
          tok_err[j]  = 1'b1;
        end else begin
          tok_keep = tok_keep | h_cov_q[j];
        end
      end
    end
    keep = (keep | tok_keep) & in_beat & alive;
    eop  = keep & (tlp_end | tok_err);
    for (int unsigned i = 0; i < NDW; i++) begin
      if (4'(i) == (h_cnt_q - 4'd1))
        null_c[i] = eop[i] && !tok_err[i] && !n_os_q && n_edb_q[0];
      else
        null_c[i] = eop[i] && !tok_err[i] && h_edb_q[(i == NDW - 1) ? i : (i + 1)];
    end

    dl_end = '0;
    dl_end[0] = dl_q;
    for (int unsigned i = 1; i < NDW; i++)
      dl_end[i] = start[i-1] && h_sdp_q[i-1];
    dl_end = dl_end & in_beat & alive;

    stp_spill = 1'b0;
    stp_rem   = '0;
    for (int unsigned j = 0; j < NDW; j++) begin
      if (start[j] && h_stp_q[j] && h_spill_q[j]) begin
        stp_spill = 1'b1;
        stp_rem   = stp_rem | h_rem_q[j];
      end
    end
  end

  logic           k_v_q;
  logic [NDW-1:0] k_keep_q, k_eop_q, k_err_q, k_null_q;
  logic [32*NDW-1:0] k_d_q;
  logic [NDW-1:0] dk_v_q;
  logic [47:0]    dk_d_q [NDW];
  logic           ferr_q;

  assign frame_err_o = ferr_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      left_q     <= '0;
      left_oh_q  <= (NDW+1)'(1);
      left_big_q <= 1'b0;
      drop_q     <= 1'b0;
      dl_q       <= 1'b0;
      dl_lo_q    <= '0;
      tend_q     <= 1'b0;
      eds_q      <= 1'b0;
      data_q     <= 1'b0;
      dead_q     <= 1'b0;
      ferr_q     <= 1'b0;
      k_v_q      <= 1'b0;
      k_keep_q   <= '0;
      k_eop_q    <= '0;
      k_err_q    <= '0;
      k_null_q   <= '0;
      k_d_q      <= '0;
      dk_v_q     <= '0;
      for (int unsigned i = 0; i < NDW; i++) dk_d_q[i] <= '0;
    end else begin
      automatic logic [10:0] l_n = left_q;
      automatic logic        open = (left_q != 11'd0);
      automatic logic [3:0]  last = h_cnt_q - 4'd1;
      ferr_q <= 1'b0;
      k_v_q  <= 1'b0;
      dk_v_q <= '0;
      k_d_q  <= h_d_q;
      for (int unsigned i = 0; i < NDW; i++)
        dk_d_q[i] <= {h_d_q[32*i +: 32], (i == 0) ? dl_lo_q : h_d_q[32*((i == 0) ? 0 : (i-1)) + 16 +: 16]};

      if (go && !h_os_q) begin
        k_v_q    <= 1'b1;
        k_keep_q <= keep;
        k_eop_q  <= eop;
        k_null_q <= null_c;
        k_err_q  <= null_c | tok_err;
        dk_v_q   <= dl_end;
        data_q   <= 1'b1;
        if (!dead_q) begin
          if (stp_spill)               l_n = stp_rem;
          else if (left_q > 11'(h_cnt_q)) l_n = left_q - 11'(h_cnt_q);
          else                         l_n = '0;
          if (stp_spill) drop_q <= full_q;
          dl_q    <= start[last[IW-1:0]] && h_sdp_q[last[IW-1:0]];
          dl_lo_q <= h_d_q[32*last[IW-1:0] + 16 +: 16];
          tend_q  <= tlp_end[last[IW-1:0]];
          eds_q   <= start[last[IW-1:0]] && h_eds_q[last[IW-1:0]];
          // A bad token, or data where an ordered set was announced.
          if (fbad || eds_q) begin
            ferr_q <= 1'b1;
            dead_q <= 1'b1;
            l_n     = '0;
            dl_q   <= 1'b0;
            tend_q <= 1'b0;
            eds_q  <= 1'b0;
          end
        end
      end else if (h_v_q && h_os_q && (go || data_q)) begin
        // An ordered set ends the data stream. Without an EDS before it, or
        // inside a packet, it is a framing error; the open TLP ends bad.
        ferr_q    <= data_q && !dead_q && !eds_q;
        k_v_q     <= 1'b1;
        k_keep_q  <= NDW'(open && !drop_q);
        k_eop_q   <= NDW'(open && !drop_q);
        k_err_q   <= NDW'(open && !drop_q);
        k_null_q  <= '0;
        l_n        = '0;
        drop_q    <= 1'b0;
        dl_q      <= 1'b0;
        tend_q    <= 1'b0;
        eds_q     <= 1'b0;
        data_q    <= 1'b0;
        dead_q    <= 1'b0;
      end
      if (!en_i) begin
        l_n     = '0;
        drop_q <= 1'b0;
        dl_q   <= 1'b0;
        tend_q <= 1'b0;
        eds_q  <= 1'b0;
        data_q <= 1'b0;
        dead_q <= 1'b0;
        ferr_q <= 1'b0;
        // A TLP cut off by the rate change still needs its end.
        if (open && !drop_q) begin
          k_v_q    <= 1'b1;
          k_keep_q <= NDW'(1);
          k_eop_q  <= NDW'(1);
          k_err_q  <= NDW'(1);
          k_null_q <= '0;
        end
      end
      left_q     <= l_n;
      left_big_q <= (l_n > 11'(NDW));
      for (int unsigned i = 0; i <= NDW; i++) left_oh_q[i] <= (l_n == 11'(i));
    end
  end

  // ---- w: pack kept DWs into the banks ----------------------------------
  // Tag bits above each DW: end, bad, nullified.
  logic [AW-1:0]  wptr_q, wvis_q, rptr_q;
  logic [AW-1:0]  avail;
  logic [NDW-1:0] w_we_q;
  logic [RW-1:0]  w_row_q [NDW];
  logic [34:0]    w_dat_q [NDW];
  logic [3:0]     k_pre [NDW+1];

  always_comb begin
    k_pre[0] = '0;
    for (int unsigned i = 0; i < NDW; i++)
      k_pre[i+1] = k_pre[i] + 4'(k_keep_q[i] && k_v_q);
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wptr_q <= '0;
      wvis_q <= '0;
      full_q <= 1'b0;
      w_we_q <= '0;
      for (int unsigned b = 0; b < NDW; b++) begin
        w_row_q[b] <= '0;
        w_dat_q[b] <= '0;
      end
    end else begin
      automatic logic [AW-1:0] used = wptr_q - rptr_q;
      w_we_q <= '0;
      for (int unsigned b = 0; b < NDW; b++) begin
        w_row_q[b] <= RW'((wptr_q + AW'(NDW - 1 - b)) >> IW);
        for (int unsigned i = 0; i < NDW; i++) begin
          if (k_v_q && k_keep_q[i] &&
              ((wptr_q[IW-1:0] + k_pre[i][IW-1:0]) == IW'(b))) begin
            w_we_q[b]  <= 1'b1;
            w_dat_q[b] <= {k_null_q[i], k_err_q[i], k_eop_q[i], k_d_q[32*i +: 32]};
          end
        end
      end
      wptr_q <= wptr_q + AW'(k_pre[NDW]);
      wvis_q <= wptr_q;           // the words w holds land on this edge
      full_q <= (used > AW'(HIGH));
    end
  end

  // ---- banks and read-ahead window --------------------------------------
  logic [34:0]    r_dat [NDW];
  logic           r_en;
  logic [3:0]     r_n;
  logic           r_v_q;
  logic [3:0]     r_n_q;
  logic [IW-1:0]  r_lo_q;
  logic [34:0]    win_q [WIN];
  logic [WW-1:0]  occ_q;
  logic [3:0]     eat;

  assign avail = wvis_q - rptr_q;
  assign r_n   = (avail >= AW'(NDW)) ? 4'(NDW) : 4'(avail);
  assign r_en  = (avail != '0) &&
                 ((occ_q + WW'(r_v_q ? r_n_q : 4'd0)) <= WW'(WIN - NDW));

  for (genvar b = 0; b < NDW; b++) begin : g_bank
    (* ram_style = "block" *) logic [34:0] mem [0:(1 << RW)-1];
    logic [34:0]   q;
    logic [RW-1:0] row;
    assign row = RW'((rptr_q + AW'(NDW - 1 - b)) >> IW);
    always_ff @(posedge clk_i) begin
      if (w_we_q[b]) mem[w_row_q[b]] <= w_dat_q[b];
      if (r_en) q <= mem[row];
    end
    assign r_dat[b] = q;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rptr_q <= '0;
      r_v_q  <= 1'b0;
      r_n_q  <= '0;
      r_lo_q <= '0;
      occ_q  <= '0;
      for (int unsigned i = 0; i < WIN; i++) win_q[i] <= '0;
    end else begin
      automatic logic [WW-1:0] base = occ_q - WW'(eat);
      r_v_q <= r_en;
      if (r_en) begin
        rptr_q <= rptr_q + AW'(r_n);
        r_n_q  <= r_n;
        r_lo_q <= rptr_q[IW-1:0];
      end
      for (int unsigned i = 0; i < WIN; i++) begin
        automatic logic [34:0] sh = win_q[i];
        for (int unsigned e = 1; e <= NDW; e++)
          if ((eat == 4'(e)) && ((i + e) < WIN)) sh = win_q[(i + e) % WIN];
        if (r_v_q && (WW'(i) >= base))
          sh = r_dat[IW'(WW'(i) - base) + r_lo_q];
        win_q[i] <= sh;
      end
      occ_q <= base + WW'(r_v_q ? r_n_q : 4'd0);
    end
  end

  // ---- DLLP queue -------------------------------------------------------
  // Two neighbouring DWs never both end a DLLP, so DWs 2p and 2p+1 share a
  // write port.
  logic [47:0]    dq_mem [DLQ];
  logic [DQW:0]   dq_w_q, dq_r_q;
  logic [DQW:0]   dq_n;
  logic           dq_v;
  logic [2:0]     dk_pre [NDL+1];
  assign dq_n = dq_w_q - dq_r_q;
  assign dq_v = (dq_n != '0);

  always_comb begin
    dk_pre[0] = '0;
    for (int unsigned p = 0; p < NDL; p++)
      dk_pre[p+1] = dk_pre[p] + 3'(dk_v_q[2*p] || dk_v_q[2*p+1]);
  end

  // ---- one beat to the DLL ----------------------------------------------
  logic           out_free;
  logic           sop_q;
  logic           has_end;
  logic [WW-2:0]  end_i;
  logic           take_dl, take_tlp;
  rivet_dll_mac_rx_beat_t beat_q, tlp_beat;
  logic           beat_v_q;

  assign beat_o       = beat_q;
  assign beat_valid_o = beat_v_q;
  assign out_free     = !beat_v_q || beat_ready_i;
  assign take_dl      = out_free && dq_v;
  assign take_tlp     = out_free && !dq_v && (has_end || (occ_q > WW'(NDW)));
  assign eat          = !take_tlp ? 4'd0 : (has_end ? (4'(end_i[IW-1:0]) + 4'd1) : 4'(NDW));

  always_comb begin
    has_end = 1'b0;
    end_i   = '0;
    for (int i = int'(NDW) - 1; i >= 0; i--) begin
      if ((WW'(i) < occ_q) && win_q[i][32]) begin
        has_end = 1'b1;
        end_i   = (WW-1)'(i);
      end
    end
    tlp_beat          = '0;
    tlp_beat.pkt_type = RIVET_MAC_PKT_TLP;
    tlp_beat.sop      = sop_q;
    tlp_beat.eop      = has_end;
    // Bytes 0 and 1 of the first DW are token (first beat) or already sent.
    for (int unsigned i = 0; i < NDW; i++) begin
      tlp_beat.data[32*i +: 16]      = win_q[i][31:16];
      tlp_beat.data[32*i + 16 +: 16] = win_q[i+1][15:0];
      tlp_beat.keep[4*i +: 2]        = {2{!has_end || ((WW-1)'(i) <= end_i)}};
      tlp_beat.keep[4*i + 2 +: 2]    = {2{!has_end || ((WW-1)'(i) <  end_i)}};
    end
    // The FCRC shares a byte with the sequence number, whose upper four bits
    // are reserved and 0 toward the LCRC.
    if (sop_q) tlp_beat.data[7:4] = 4'h0;
    if (has_end && win_q[end_i][33]) begin
      tlp_beat           = '0;
      tlp_beat.pkt_type  = RIVET_MAC_PKT_TLP;
      tlp_beat.sop       = 1'b1;
      tlp_beat.eop       = 1'b1;
      tlp_beat.err       = 1'b1;
      tlp_beat.nullified = win_q[end_i][34];
      tlp_beat.keep      = 32'h0000_00FF;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      beat_q   <= '0;
      beat_v_q <= 1'b0;
      sop_q    <= 1'b1;
      dq_w_q   <= '0;
      dq_r_q   <= '0;
      for (int unsigned i = 0; i < DLQ; i++) dq_mem[i] <= '0;
    end else begin
      if (out_free) beat_v_q <= take_dl || take_tlp;
      if (take_dl) begin
        beat_q            <= '0;
        beat_q.data[47:0] <= dq_mem[dq_r_q[DQW-1:0]];
        beat_q.keep       <= 32'h0000_00FF;
        beat_q.sop        <= 1'b1;
        beat_q.eop        <= 1'b1;
        beat_q.pkt_type   <= RIVET_MAC_PKT_DLLP;
        dq_r_q            <= dq_r_q + 1'b1;
      end else if (take_tlp) begin
        beat_q <= tlp_beat;
        sop_q  <= has_end;
      end
      // No room: the DLLPs of this beat are lost, as on a bad CRC (3.5.2.2).
      if (dq_n <= (DQW+1)'(DLQ - NDL)) begin
        for (int unsigned p = 0; p < NDL; p++)
          if (dk_v_q[2*p] || dk_v_q[2*p+1])
            dq_mem[dq_w_q[DQW-1:0] + DQW'(dk_pre[p])] <= dk_v_q[2*p] ? dk_d_q[2*p] : dk_d_q[2*p+1];
        dq_w_q <= dq_w_q + (DQW+1)'(dk_pre[NDL]);
      end
    end
  end

endmodule : rivet_mac_rx_blk

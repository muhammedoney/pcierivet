// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Per-lane TX scrambler (symbol plane, before PIPE / 8b/10b in PHY).
// Outputs are registered so LFSR XOR does not chain into lane remap / PIPE TX.
//
// At 128b/130b it also writes what depends on the bits on the lane (Base 4.0,
// 4.2.2.4, 4.2.4.1, 4.2.7.2): the DC balance Symbols 14 and 15 of a TS, and
// the data parity and LFSR value in Symbols 13 to 15 of a SKP set.

module rivet_mac_scrambler #(
  parameter int unsigned LANES           = 1,
  parameter int unsigned PIPE_DATA_WIDTH = 16
) (
  input  logic pclk_i,
  input  logic rst_ni,
  input  logic [2:0] rate_i = rivet_pkg::RIVET_PIPE_RATE_GEN2,

  input  logic [PIPE_DATA_WIDTH*LANES-1:0] data_i,
  input  logic [2*LANES-1:0]               datak_i,
  input  logic [2*LANES-1:0]               os_d_i,
  input  logic                             valid_i,
  input  logic                             blk_start_i = 1'b0,
  input  logic                             pause_i = 1'b0,   // valid_i is low, the stream goes on
  input  logic [LANES-1:0]                 lane_en_i,

  output logic [PIPE_DATA_WIDTH*LANES-1:0] data_o,
  output logic [2*LANES-1:0]               datak_o,
  output logic                             valid_o,
  output logic                             os_o,
  output logic                             blk_start_o
);

  import rivet_pkg::*;

  localparam int unsigned SYMS = PIPE_DATA_WIDTH / 8;

`ifndef SYNTHESIS
  initial begin
    // 32 elaborates for Gen3. 64 elaborates for Gen4. The 64-bit block
    // pipe is a later slice.
    if (!(PIPE_DATA_WIDTH == 16 || PIPE_DATA_WIDTH == 32 ||
          PIPE_DATA_WIDTH == 64))
      $error("rivet_mac_scrambler: PIPE_DATA_WIDTH must be 16, 32, or 64 (got %0d)",
             PIPE_DATA_WIDTH);
  end
`endif

  logic [15:0] lfsr_q [LANES];
  logic [15:0] lfsr_next [LANES];
  logic [22:0] lfsr23_q [LANES];
  logic [22:0] lfsr23_next [LANES];

  // 128b/130b. A 16-bit PIPE never runs at a block rate.
  typedef enum logic [2:0] {
    K_DATA, K_TS, K_SKP, K_EIEOS, K_OTHER
  } kind_e;
  logic        blk_rate, g4;
  kind_e       kind   [LANES];     // of the block this word belongs to
  kind_e       kind_q [LANES];
  logic [1:0]  widx, widx_q;       // word of the block
  logic        last_word;
  logic        prev_data_q;        // the block before this one was data
  assign blk_rate  = (PIPE_DATA_WIDTH > 16) && rivet_pipe_block_rate(rate_i);
  assign g4        = (rate_i == RIVET_PIPE_RATE_GEN4);
  assign widx      = blk_start_i ? 2'd0 : (widx_q + 2'd1);
  assign last_word = g4 ? (widx == 2'd1) : (widx == 2'd3);
  logic [PIPE_DATA_WIDTH*LANES-1:0] data_scr;
  logic [PIPE_DATA_WIDTH*LANES-1:0] data_q;
  logic [2*LANES-1:0]               datak_q;
  logic                             valid_q;
  logic                             os_q;
  logic                             blk_start_q;
  logic [LANES-1:0]                 par_q;     // data parity

  always_comb begin
    data_scr = data_i;
    for (int unsigned l = 0; l < LANES; l++) begin
      lfsr_next[l] = lfsr_q[l];
      lfsr23_next[l] = lfsr23_q[l];
      kind[l] = kind_q[l];
      if (blk_start_i) begin
        if (!os_d_i[2*l]) kind[l] = K_DATA;
        else case (data_i[PIPE_DATA_WIDTH*l +: 8])
          RIVET_SYM_TS1_BLK, RIVET_SYM_TS2_BLK: kind[l] = K_TS;
          RIVET_SYM_SKP_BLK:                    kind[l] = K_SKP;
          RIVET_SYM_EIEOS_BLK:                  kind[l] = K_EIEOS;
          default:                              kind[l] = K_OTHER;
        endcase
      end
      if (blk_rate && valid_i && lane_en_i[l]) begin
        automatic logic [22:0] st = lfsr23_q[l];
        for (int unsigned s = 0; s < SYMS; s++) begin
          automatic logic [30:0] stp;
          // Four Symbols per word at 8.0 GT/s, also on a 64-bit PIPE.
          if ((s >= 4) && !g4) continue;
          stp = rivet_lfsr23_byte(st);
          st  = stp[30:8];
          if ((kind[l] == K_DATA) ||
              ((kind[l] == K_TS) && !(blk_start_i && (s == 0))))
            data_scr[PIPE_DATA_WIDTH*l + 8*s +: 8] =
                data_i[PIPE_DATA_WIDTH*l + 8*s +: 8] ^ stp[7:0];
        end
        // A SKP set holds the LFSR and carries it, an EIEOS restarts it.
        if (kind[l] == K_SKP) begin
          if (last_word) begin
            automatic logic [23:0] tail;
            automatic int unsigned s13 = (g4 && (SYMS > 4)) ? (SYMS - 3) : 1;
            tail = {lfsr23_q[l][7:0], lfsr23_q[l][15:8],
                    prev_data_q ? par_q[l] : ~lfsr23_q[l][22], lfsr23_q[l][22:16]};
            for (int unsigned b = 0; b < 3; b++)
              if (s13 + b < SYMS)
                data_scr[PIPE_DATA_WIDTH*l + 8*(s13 + b) +: 8] = tail[8*b +: 8];
          end
        end else
          lfsr23_next[l] = (kind[l] == K_EIEOS) ? rivet_lfsr23_seed(l) : st;
      end else if (valid_i && lane_en_i[l]) begin
        for (int unsigned s = 0; s < SYMS; s++) begin
          automatic logic [7:0]  din;
          automatic logic        is_k;
          automatic logic        os_d;
          automatic logic [23:0] step;
          // 32-bit pipe, Gen1/Gen2: only the low 16 bits are symbols.
          if ((PIPE_DATA_WIDTH > 16) && (s >= 2))
            continue;
          din  = data_i[PIPE_DATA_WIDTH*l + 8*s +: 8];
          is_k = datak_i[2*l + s];
          os_d = os_d_i[2*l + s];
          if (is_k && (din == RIVET_SYM_COM)) begin
            lfsr_next[l] = RIVET_LFSR_SEED;
          end else if (!(is_k && (din == RIVET_SYM_SKP))) begin
            step = rivet_lfsr_step(lfsr_next[l]);
            lfsr_next[l] = step[23:8];
            if (!is_k && !os_d)
              data_scr[PIPE_DATA_WIDTH*l + 8*s +: 8] = din ^ step[7:0];
          end
        end
      end
    end
  end

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      data_q  <= '0;
      datak_q <= '0;
      valid_q     <= 1'b0;
      os_q        <= 1'b0;
      blk_start_q <= 1'b0;
      for (int unsigned l = 0; l < LANES; l++) begin
        lfsr_q[l]   <= RIVET_LFSR_SEED;
        lfsr23_q[l] <= rivet_lfsr23_seed(l);
      end
    end else begin
      data_q      <= data_scr;
      datak_q     <= datak_i;
      valid_q     <= valid_i;
      os_q        <= rivet_pkg::rivet_pipe_block_rate(rate_i) ? (|os_d_i) : 1'b0;
      blk_start_q <= rivet_pkg::rivet_pipe_block_rate(rate_i) ? blk_start_i : 1'b0;
      for (int unsigned l = 0; l < LANES; l++) begin
        lfsr_q[l]   <= lfsr_next[l];
        lfsr23_q[l] <= lfsr23_next[l];
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Second half, on the registered word: data parity and DC balance.
  // ---------------------------------------------------------------------------
  if (PIPE_DATA_WIDTH > 16) begin : g_blk
    localparam int unsigned PW = PIPE_DATA_WIDTH;
    logic              g4_q, last_q, pause_q;
    logic [3:0]        ones_q [LANES][SYMS];   // ones in each Symbol of data_q
    // Ones minus zeros of the TS sets sent (4.2.4.1). Symbols 14 and 15 pull it
    // back at 16 and at 32, so it stays far inside 10 bits.
    logic signed [9:0] dc_q   [LANES];
    logic signed [9:0] tail_q [LANES];         // the last word of a TS, one cycle later
    logic signed [9:0] dc11   [LANES];         // at the end of Symbol 11
    logic signed [9:0] body   [LANES];
    logic signed [9:0] tail   [LANES];
    logic [LANES-1:0]  fix14, fix15;
    logic              eie_data_q;             // an EIEOS after a data block

    function automatic logic signed [9:0] disp(input logic [3:0] ones);
      return $signed({5'd0, ones, 1'b0}) - 10'sd8;
    endfunction

    always_comb begin
      data_o = data_q;
      for (int unsigned l = 0; l < LANES; l++) begin
        automatic int unsigned s14 = 2;
        dc11[l]  = dc_q[l];
        body[l]  = '0;
        tail[l]  = '0;
        if (SYMS > 4) begin
          if (g4_q) begin
            s14 = SYMS - 2;
            for (int unsigned s = 0; s < 4; s++) dc11[l] = dc11[l] + disp(ones_q[l][s]);
          end
        end
        for (int unsigned s = 0; s < SYMS; s++)
          if (g4_q || (s < 4)) begin
            body[l] = body[l] + disp(ones_q[l][s]);
            if (s < s14) tail[l] = tail[l] + disp(ones_q[l][s]);
          end
        fix14[l] = (dc11[l] > 10'sd31) || (dc11[l] < -10'sd31);
        fix15[l] = (dc11[l] > 10'sd15) || (dc11[l] < -10'sd15);
        // 20h 08h have six zeros more than ones, DFh F7h six ones more.
        tail[l] = tail[l] +
            (fix14[l] ? (dc11[l][9] ? 10'sd6 : -10'sd6) : disp(ones_q[l][s14])) +
            (fix15[l] ? (dc11[l][9] ? 10'sd6 : -10'sd6) : disp(ones_q[l][s14 + 1]));
        if (valid_q && last_q && (kind_q[l] == K_TS)) begin
          if (fix14[l]) data_o[PW*l + 8*s14     +: 8] = dc11[l][9] ? 8'hDF : 8'h20;
          if (fix15[l]) data_o[PW*l + 8*s14 + 8 +: 8] = dc11[l][9] ? 8'hF7 : 8'h08;
        end
      end
    end

    always_ff @(posedge pclk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        g4_q        <= 1'b0;
        last_q      <= 1'b0;
        pause_q     <= 1'b0;
        widx_q      <= '0;
        prev_data_q <= 1'b0;
        eie_data_q  <= 1'b0;
        par_q       <= '0;
        for (int unsigned l = 0; l < LANES; l++) begin
          kind_q[l] <= K_OTHER;
          dc_q[l]   <= '0;
          tail_q[l] <= '0;
          for (int unsigned s = 0; s < SYMS; s++) ones_q[l][s] <= '0;
        end
      end else begin
        g4_q   <= g4;
        last_q <= last_word;
        pause_q <= pause_i;
        if (valid_i) begin
          widx_q <= widx;
          if (blk_start_i) begin
            prev_data_q <= (kind_q[0] == K_DATA);
            eie_data_q  <= (kind_q[0] == K_DATA) && (kind[0] == K_EIEOS);
          end
        end else begin
          eie_data_q <= 1'b0;
        end
        for (int unsigned l = 0; l < LANES; l++) begin
          if (!pause_i)
            kind_q[l] <= (valid_i && blk_rate) ? kind[l] : K_OTHER;
          for (int unsigned s = 0; s < SYMS; s++)
            ones_q[l][s] <= 4'($countones(data_scr[PW*l + 8*s +: 8]));

          // Even parity of the data blocks since the last SDS or SKP.
          if (valid_q) begin
            if (kind_q[l] == K_DATA)
              par_q[l] <= par_q[l] ^ (^data_q[PW*l +: PW]);
            else if ((kind_q[l] != K_SKP) || last_q)
              par_q[l] <= 1'b0;
          end

          // Electrical Idle and an EIEOS after a data block set it to 0.
          tail_q[l] <= (valid_q && last_q && (kind_q[l] == K_TS)) ? tail[l] : '0;
          if ((!valid_q && !pause_q) || eie_data_q)
            dc_q[l] <= '0;
          else
            dc_q[l] <= dc_q[l] + tail_q[l] +
                       ((valid_q && (kind_q[l] == K_TS) && !last_q) ? body[l] : 10'sd0);
        end
      end
    end
  end else begin : g_no_blk
    assign data_o      = data_q;
    assign widx_q      = '0;
    assign prev_data_q = 1'b0;
    assign par_q       = '0;
    for (genvar l = 0; l < LANES; l++) begin : g_k
      assign kind_q[l] = K_OTHER;
    end
  end

  assign datak_o     = datak_q;
  assign valid_o     = valid_q;
  assign os_o        = os_q;
  assign blk_start_o = blk_start_q;

endmodule : rivet_mac_scrambler

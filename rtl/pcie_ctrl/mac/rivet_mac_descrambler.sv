// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Per-lane RX descrambler (symbol plane, after PIPE).
//
// 128b/130b (Base 4.0, 4.2.2.4): data blocks and TS Symbols 1 to 15 are
// scrambled. An EIEOS restarts the LFSR, a SKP set holds it, whatever length
// the PHY's elastic buffer gave the set. Before the first EIEOS the output is
// noise, and os_rx finds no TS in it.

module rivet_mac_descrambler #(
  parameter int unsigned LANES           = 1,
  parameter int unsigned PIPE_DATA_WIDTH = 16
) (
  input  logic pclk_i,
  input  logic rst_ni,
  input  logic [2:0] rate_i = rivet_pkg::RIVET_PIPE_RATE_GEN2,

  input  logic [PIPE_DATA_WIDTH*LANES-1:0] data_i,
  input  logic [2*LANES-1:0]               datak_i,
  input  logic [LANES-1:0]                 valid_i,
  input  logic [LANES-1:0]                 lane_en_i,
  input  logic [LANES-1:0]                 os_block_i = '0,
  input  logic [LANES-1:0]                 block_start_i = '0,

  output logic [PIPE_DATA_WIDTH*LANES-1:0] data_o,
  output logic [2*LANES-1:0]               datak_o,
  output logic [LANES-1:0]                 valid_o,
  output logic [LANES-1:0]                 os_block_o,
  output logic [LANES-1:0]                 block_start_o
);

  import rivet_pkg::*;

  localparam int unsigned SYMS = PIPE_DATA_WIDTH / 8;

`ifndef SYNTHESIS
  initial begin
    // 32 elaborates for Gen3. 64 elaborates for Gen4. The 64-bit block
    // pipe is a later slice.
    if (!(PIPE_DATA_WIDTH == 16 || PIPE_DATA_WIDTH == 32 ||
          PIPE_DATA_WIDTH == 64))
      $error("rivet_mac_descrambler: PIPE_DATA_WIDTH must be 16, 32, or 64 (got %0d)",
             PIPE_DATA_WIDTH);
  end
`endif

  function automatic logic is_short_os_k(input logic [7:0] s);
    return (s == RIVET_SYM_SKP) || (s == RIVET_SYM_FTS) || (s == RIVET_SYM_IDL);
  endfunction

  logic [15:0] lfsr_q     [LANES];
  logic [22:0] lfsr23_q   [LANES];
  logic [22:0] lfsr23_next [LANES];
  // 128b/130b. A 16-bit PIPE never runs at a block rate.
  typedef enum logic [1:0] {
    K_DATA, K_TS, K_SKP, K_OTHER
  } kind_e;
  kind_e       kind   [LANES];
  kind_e       kind_q [LANES];
  logic [LANES-1:0] eie_d, eie_q;    // inside an EIEOS
  logic        blk_rate, g4;
  assign blk_rate = (PIPE_DATA_WIDTH > 16) && rivet_pipe_block_rate(rate_i);
  assign g4       = (rate_i == RIVET_PIPE_RATE_GEN4);
  logic [LANES-1:0] os_q;
  logic [LANES-1:0] start_q;
  logic [4:0]  os_left_q  [LANES];
  logic        com_pend_q [LANES];
  logic [15:0] lfsr_next  [LANES];
  logic [4:0]  os_left_n  [LANES];
  logic        com_pend_n [LANES];
  logic [PIPE_DATA_WIDTH*LANES-1:0] data_d;
  // Registered so the LFSR xor is not in the same cycle as the MAC
  // symbol window and the TLP byte insert (Gen2 pclk is 250 MHz).
  logic [PIPE_DATA_WIDTH*LANES-1:0] data_q;
  logic [2*LANES-1:0]               datak_q;
  logic [LANES-1:0]                 valid_q;

  always_comb begin
    data_d = data_i;
    for (int unsigned l = 0; l < LANES; l++) begin
      lfsr_next[l]   = lfsr_q[l];
      lfsr23_next[l] = lfsr23_q[l];
      os_left_n[l]   = os_left_q[l];
      com_pend_n[l]  = com_pend_q[l];
      kind[l]        = kind_q[l];
      eie_d[l]       = eie_q[l];
      if (blk_rate && valid_i[l] && lane_en_i[l]) begin
        automatic logic [22:0] st  = lfsr23_q[l];
        automatic logic        eie = 1'b0;
        if (block_start_i[l]) begin
          if (!os_block_i[l]) kind[l] = K_DATA;
          else case (data_i[PIPE_DATA_WIDTH*l +: 8])
            RIVET_SYM_TS1_BLK, RIVET_SYM_TS2_BLK: kind[l] = K_TS;
            RIVET_SYM_SKP_BLK:                    kind[l] = K_SKP;
            default:                              kind[l] = K_OTHER;
          endcase
          eie = os_block_i[l] && (data_i[PIPE_DATA_WIDTH*l +: 8] == 8'h00) &&
                (data_i[PIPE_DATA_WIDTH*l + 8 +: 8] == (g4 ? 8'h00 : 8'hFF));
        end
        for (int unsigned s = 0; s < SYMS; s++) begin
          automatic logic [30:0] stp;
          // Four Symbols per word at 8.0 GT/s, also on a 64-bit PIPE.
          if ((s >= 4) && !g4) continue;
          stp = rivet_lfsr23_byte(st);
          st  = stp[30:8];
          if ((kind[l] == K_DATA) ||
              ((kind[l] == K_TS) && !(block_start_i[l] && (s == 0))))
            data_d[PIPE_DATA_WIDTH*l + 8*s +: 8] =
                data_i[PIPE_DATA_WIDTH*l + 8*s +: 8] ^ stp[7:0];
        end
        eie_d[l] = block_start_i[l] ? eie : eie_q[l];
        if (eie_d[l])
          lfsr23_next[l] = rivet_lfsr23_seed(l);
        else if (kind[l] != K_SKP)
          lfsr23_next[l] = st;
      end else if (valid_i[l] && lane_en_i[l]) begin
        for (int unsigned s = 0; s < SYMS; s++) begin
          automatic logic [7:0]  din;
          automatic logic        is_k;
          automatic logic        in_os;
          automatic logic [23:0] step;
          automatic logic [7:0]  nxt;
          automatic logic        this_os;
          // 32-bit pipe, Gen1/Gen2: only the low 16 bits are symbols.
          if ((PIPE_DATA_WIDTH > 16) && (s >= 2))
            continue;
          din   = data_i[PIPE_DATA_WIDTH*l + 8*s +: 8];
          is_k  = datak_i[2*l + s];
          in_os = (os_left_n[l] != 5'd0);

          this_os = in_os;

          if (is_k && (din == RIVET_SYM_COM)) begin
            lfsr_next[l]  = RIVET_LFSR_SEED;
            com_pend_n[l] = 1'b0;
            if (((s + 1) < 2) && datak_i[2*l + (s + 1)]) begin
              nxt = data_i[PIPE_DATA_WIDTH*l + 8*(s+1) +: 8];
              // A SKP set has no fixed length: the PHY's elastic buffer leaves
              // 1 to 5 SKP (4.2.7). Each SKP is skipped below by itself, and
              // the first other Symbol is data.
              if (nxt == RIVET_SYM_SKP)
                os_left_n[l] = 5'd0;
              else if (is_short_os_k(nxt))
                os_left_n[l] = 5'(RIVET_SHORT_OS_LEN - 1);
              else
                os_left_n[l] = 5'(RIVET_TS_LEN - 1);
            end else begin
              // Second 16-bit phase: classify on the next Symbol.
              com_pend_n[l] = 1'b1;
              os_left_n[l]  = 5'd0;
            end
          end else if (com_pend_n[l]) begin
            com_pend_n[l] = 1'b0;
            this_os       = 1'b1;
            if (is_k && (din == RIVET_SYM_SKP))
              os_left_n[l] = 5'd0;
            else if (is_k && is_short_os_k(din))
              os_left_n[l] = 5'(RIVET_SHORT_OS_LEN - 2);
            else
              os_left_n[l] = 5'(RIVET_TS_LEN - 2);
            if (!(is_k && (din == RIVET_SYM_SKP))) begin
              step         = rivet_lfsr_step(lfsr_next[l]);
              lfsr_next[l] = step[23:8];
            end
          end else if (is_k && (din == RIVET_SYM_SKP)) begin
            if (in_os) os_left_n[l] = os_left_n[l] - 5'd1;
          end else begin
            step         = rivet_lfsr_step(lfsr_next[l]);
            lfsr_next[l] = step[23:8];
            if (!is_k && !this_os)
              data_d[PIPE_DATA_WIDTH*l + 8*s +: 8] = din ^ step[7:0];
            if (in_os) os_left_n[l] = os_left_n[l] - 5'd1;
          end
        end
      end
    end
  end

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      data_q  <= '0;
      datak_q <= '0;
      valid_q <= '0;
      os_q    <= '0;
      start_q <= '0;
      for (int unsigned l = 0; l < LANES; l++) begin
        lfsr_q[l]     <= RIVET_LFSR_SEED;
        lfsr23_q[l]   <= rivet_lfsr23_seed(l);
        os_left_q[l]  <= '0;
        com_pend_q[l] <= 1'b0;
        kind_q[l]     <= K_OTHER;
      end
      eie_q   <= '0;
    end else begin
      data_q  <= data_d;
      datak_q <= datak_i;
      valid_q <= valid_i;
      os_q    <= os_block_i;
      start_q <= block_start_i;
      for (int unsigned l = 0; l < LANES; l++) begin
        lfsr_q[l]     <= lfsr_next[l];
        lfsr23_q[l]   <= lfsr23_next[l];
        os_left_q[l]  <= os_left_n[l];
        com_pend_q[l] <= com_pend_n[l];
        kind_q[l]     <= blk_rate ? kind[l] : K_OTHER;
      end
      eie_q <= blk_rate ? eie_d : '0;
    end
  end

  assign data_o        = data_q;
  assign datak_o       = datak_q;
  assign valid_o       = valid_q;
  assign os_block_o    = os_q;
  assign block_start_o = start_q;

endmodule : rivet_mac_descrambler

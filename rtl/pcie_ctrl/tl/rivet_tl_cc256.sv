// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Wide Completer Completion port in the PG213 dword-aligned layout to
// 64-bit wire beats. The descriptor and the wire header are both three DW
// and the payload follows in DW3, so each user beat goes out as it is, a
// dword pair at a time, with DW0-2 of the first beat replaced by the
// header. User beats are dense except the last. A Dword Count of 0 sends a
// Cpl without data.

module rivet_tl_cc256 #(
  parameter int unsigned DATA_W = 256
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  // Completer ID used when the descriptor's Completer ID Enable is 0.
  input  logic [15:0]          own_id_i,

  input  logic [DATA_W-1:0]    s_axis_cc_tdata,
  input  logic [DATA_W/32-1:0] s_axis_cc_tkeep,
  input  logic                 s_axis_cc_tlast,
  input  logic                 s_axis_cc_tvalid,
  output logic                 s_axis_cc_tready,
  input  logic [32:0]          s_axis_cc_tuser,

  output logic [63:0]  tx_tdata_o,
  output logic [7:0]   tx_tkeep_o,
  output logic         tx_tlast_o,
  output logic         tx_tvalid_o,
  input  logic         tx_tready_i,

  output logic         tx_accept_o,
  output logic [7:0]   tx_hdr0_o,
  output logic [9:0]   tx_len_dw_o
);

  import rivet_pkg::*;

  localparam int unsigned ND = DATA_W / 32;   // dwords per user beat
  localparam int unsigned NP = ND / 2;        // 64-bit wire beats per user beat
  localparam int unsigned PW = $clog2(NP);

  typedef enum logic [0:0] {
    ST_IDLE = 1'b0,
    ST_SER  = 1'b1
  } st_e;

  st_e               st_q;
  logic [DATA_W-1:0] buf_q;
  logic [ND-1:0]     keep_q;
  logic              last_q;
  logic [PW-1:0]     idx_q;
  logic [95:0]       desc_q;
  logic [95:0]       hdr;
  logic              pair_final;   // the last kept pair of this user beat
  logic              pkt_final;    // the last wire beat of the completion

  assign hdr = rivet_cc_hdr(desc_q, own_id_i);

  always_comb begin
    pair_final = (idx_q == PW'(NP - 1));
    for (int unsigned p = 0; p < NP; p++)
      if ((PW'(p) == idx_q) && (p + 1 < NP) && !keep_q[2*(p + 1)])
        pair_final = 1'b1;
  end
  assign pkt_final = pair_final && last_q;

  assign tx_tvalid_o = (st_q == ST_SER);
  assign tx_tdata_o  = buf_q[64*idx_q +: 64];
  assign tx_tkeep_o  = {{4{keep_q[2*idx_q + 1]}}, {4{keep_q[2*idx_q]}}};
  assign tx_tlast_o  = pkt_final;
  assign tx_hdr0_o   = hdr[7:0];
  assign tx_len_dw_o = desc_q[41:32];
  assign tx_accept_o = tx_tvalid_o && tx_tready_i && tx_tlast_o;

  // Take the next user beat in the cycle the current one's last pair leaves.
  assign s_axis_cc_tready = (st_q == ST_IDLE) ||
                            ((st_q == ST_SER) && pair_final && !last_q && tx_tready_i);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q   <= ST_IDLE;
      buf_q  <= '0;
      keep_q <= '0;
      last_q <= 1'b0;
      idx_q  <= '0;
      desc_q <= '0;
    end else begin
      unique case (st_q)
        ST_IDLE: begin
          if (s_axis_cc_tvalid && s_axis_cc_tready) begin
            automatic logic [95:0] d = s_axis_cc_tdata[95:0];
            automatic logic        nd = (d[42:32] == 11'd0);
            desc_q <= d;
            buf_q  <= {s_axis_cc_tdata[DATA_W-1:96], rivet_cc_hdr(d, own_id_i)};
            // A Cpl without data is the header alone, whatever else is kept.
            keep_q <= nd ? ND'(3'b111) : (s_axis_cc_tkeep | ND'(3'b111));
            last_q <= s_axis_cc_tlast || nd;
            idx_q  <= '0;
            st_q   <= ST_SER;
          end
        end
        ST_SER: begin
          if (s_axis_cc_tvalid && s_axis_cc_tready) begin
            buf_q  <= s_axis_cc_tdata;
            keep_q <= s_axis_cc_tkeep;
            last_q <= s_axis_cc_tlast;
            idx_q  <= '0;
          end else if (tx_tvalid_o && tx_tready_i) begin
            if (pkt_final)
              st_q <= ST_IDLE;
            else
              idx_q <= idx_q + 1'b1;
          end
        end
        default: st_q <= ST_IDLE;
      endcase
    end
  end

  wire unused_usr = |s_axis_cc_tuser;

endmodule : rivet_tl_cc256

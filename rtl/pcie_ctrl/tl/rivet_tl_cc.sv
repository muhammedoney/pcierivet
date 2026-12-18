// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// 64-bit Completer Completion port in the PG213 dword-aligned layout to
// wire Cpl/CplD bytes. User beat 0 = descriptor DW1:DW0, beat 1 = first
// data DW : descriptor DW2, then the rest of the payload. The wire header
// is three DW too, so payload beats pass through. A Dword Count of 0 sends
// a Cpl without data.

module rivet_tl_cc (
  input  logic        clk_i,
  input  logic        rst_ni,
  // Completer ID used when the descriptor's Completer ID Enable is 0.
  input  logic [15:0] own_id_i,

  input  logic [63:0] s_axis_cc_tdata,
  input  logic [1:0]  s_axis_cc_tkeep,
  input  logic        s_axis_cc_tlast,
  input  logic        s_axis_cc_tvalid,
  output logic        s_axis_cc_tready,
  input  logic [32:0] s_axis_cc_tuser,

  output logic [63:0] tx_tdata_o,
  output logic [7:0]  tx_tkeep_o,
  output logic        tx_tlast_o,
  output logic        tx_tvalid_o,
  input  logic        tx_tready_i,

  output logic        tx_accept_o,
  output logic [7:0]  tx_hdr0_o,
  output logic [9:0]  tx_len_dw_o
);

  import rivet_pkg::*;

  typedef enum logic [2:0] {
    ST_D0   = 3'd0,
    ST_D1   = 3'd1,
    ST_TX0  = 3'd2,
    ST_TX1  = 3'd3,
    ST_PASS = 3'd4
  } st_e;

  st_e          st_q;
  logic [63:0]  d0_q;       // descriptor DW1:DW0
  logic [63:0]  d1_q;       // data0 : descriptor DW2
  logic         d1_last_q;
  logic [95:0]  hdr;
  logic         has_data;

  assign hdr      = rivet_cc_hdr({d1_q[31:0], d0_q}, own_id_i);
  assign has_data = (d0_q[42:32] != 11'd0);

  assign s_axis_cc_tready = (st_q == ST_D0) || (st_q == ST_D1) ||
                            ((st_q == ST_PASS) && tx_tready_i);

  assign tx_tvalid_o = (st_q == ST_TX0) || (st_q == ST_TX1) ||
                       ((st_q == ST_PASS) && s_axis_cc_tvalid);
  assign tx_tdata_o  = (st_q == ST_TX0) ? hdr[63:0] :
                       (st_q == ST_TX1) ? {has_data ? d1_q[63:32] : 32'h0, hdr[95:64]} :
                       s_axis_cc_tdata;
  assign tx_tkeep_o  = (st_q == ST_TX0) ? 8'hFF :
                       (st_q == ST_TX1) ? (has_data ? 8'hFF : 8'h0F) :
                       {{4{s_axis_cc_tkeep[1]}}, {4{s_axis_cc_tkeep[0]}}};
  assign tx_tlast_o  = ((st_q == ST_TX1) && (d1_last_q || !has_data)) ||
                       ((st_q == ST_PASS) && s_axis_cc_tlast);
  assign tx_hdr0_o   = hdr[7:0];
  assign tx_len_dw_o = d0_q[41:32];
  assign tx_accept_o = tx_tvalid_o && tx_tready_i && tx_tlast_o;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q      <= ST_D0;
      d0_q      <= '0;
      d1_q      <= '0;
      d1_last_q <= 1'b0;
    end else begin
      unique case (st_q)
        ST_D0: begin
          if (s_axis_cc_tvalid && s_axis_cc_tready) begin
            d0_q <= s_axis_cc_tdata;
            st_q <= ST_D1;
          end
        end
        ST_D1: begin
          if (s_axis_cc_tvalid && s_axis_cc_tready) begin
            d1_q      <= s_axis_cc_tdata;
            d1_last_q <= s_axis_cc_tlast;
            st_q      <= ST_TX0;
          end
        end
        ST_TX0: begin
          if (tx_tvalid_o && tx_tready_i) st_q <= ST_TX1;
        end
        ST_TX1: begin
          if (tx_tvalid_o && tx_tready_i)
            st_q <= (d1_last_q || !has_data) ? ST_D0 : ST_PASS;
        end
        ST_PASS: begin
          if (s_axis_cc_tvalid && s_axis_cc_tready && s_axis_cc_tlast)
            st_q <= ST_D0;
        end
        default: st_q <= ST_D0;
      endcase
    end
  end

  wire unused_usr = |s_axis_cc_tuser;

endmodule : rivet_tl_cc

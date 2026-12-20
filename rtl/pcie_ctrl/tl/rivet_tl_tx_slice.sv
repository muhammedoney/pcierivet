// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Register slice on the transaction-layer TX stream, between the source
// mux and the credit gate. Two entries, registered valid and ready, one
// beat per cycle in and out. It cuts the combinational path from the
// sources' handshakes through the arbiter into the credit gate's header
// decode, at the cost of one PCLK of latency per TLP.

module rivet_tl_tx_slice #(
  parameter int unsigned DATA_W = 64,
  parameter int unsigned KEEP_W = 8
) (
  input  logic              clk_i,
  input  logic              rst_ni,

  input  logic [DATA_W-1:0] s_tdata_i,
  input  logic [KEEP_W-1:0] s_tkeep_i,
  input  logic              s_tlast_i,
  input  logic              s_tvalid_i,
  output logic              s_tready_o,

  output logic [DATA_W-1:0] m_tdata_o,
  output logic [KEEP_W-1:0] m_tkeep_o,
  output logic              m_tlast_o,
  output logic              m_tvalid_o,
  input  logic              m_tready_i
);

  typedef struct packed {
    logic [DATA_W-1:0] d;
    logic [KEEP_W-1:0] k;
    logic              l;
  } beat_t;

  beat_t main_q, skid_q;
  logic  main_v_q, skid_v_q;

  // Ready while the skid entry is free: a beat accepted while the output
  // stalls parks there, so s_tready_o depends only on registers.
  assign s_tready_o = !skid_v_q;
  assign m_tvalid_o = main_v_q;
  assign m_tdata_o  = main_q.d;
  assign m_tkeep_o  = main_q.k;
  assign m_tlast_o  = main_q.l;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      main_q   <= '0;
      skid_q   <= '0;
      main_v_q <= 1'b0;
      skid_v_q <= 1'b0;
    end else begin
      if (!main_v_q || m_tready_i) begin
        // The output takes a new beat: the parked one first.
        if (skid_v_q) begin
          main_q   <= skid_q;
          main_v_q <= 1'b1;
          skid_v_q <= 1'b0;
        end else if (s_tvalid_i) begin
          main_q   <= '{d: s_tdata_i, k: s_tkeep_i, l: s_tlast_i};
          main_v_q <= 1'b1;
        end else begin
          main_v_q <= 1'b0;
        end
      end else if (s_tvalid_i && s_tready_o) begin
        // Output stalled: park the incoming beat.
        skid_q   <= '{d: s_tdata_i, k: s_tkeep_i, l: s_tlast_i};
        skid_v_q <= 1'b1;
      end
    end
  end

endmodule

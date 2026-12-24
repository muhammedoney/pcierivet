// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Packs the 64-bit beats of a transaction-layer source into full DATA_W
// beats. The link takes DATA_W bits per cycle and allows no gap inside a TLP,
// so every beat but the last has to be full. A register stage, one 64-bit
// beat per cycle in. At DATA_W 64 the beats pass through.

module rivet_tl_tx_pack #(
  parameter int unsigned DATA_W = 128
) (
  input  logic                clk_i,
  input  logic                rst_ni,

  input  logic [63:0]         s_tdata_i,
  input  logic [7:0]          s_tkeep_i,
  input  logic                s_tlast_i,
  input  logic                s_tvalid_i,
  output logic                s_tready_o,

  output logic [DATA_W-1:0]   m_tdata_o,
  output logic [DATA_W/8-1:0] m_tkeep_o,
  output logic                m_tlast_o,
  output logic                m_tvalid_o,
  input  logic                m_tready_i
);

  generate
    if (DATA_W <= 64) begin : g_pass
      assign m_tdata_o  = s_tdata_i;
      assign m_tkeep_o  = s_tkeep_i;
      assign m_tlast_o  = s_tlast_i;
      assign m_tvalid_o = s_tvalid_i;
      assign s_tready_o = m_tready_i;
      wire unused_ok = clk_i ^ rst_ni;
    end else begin : g_pack
      localparam int unsigned N  = DATA_W / 64;
      localparam int unsigned IW = $clog2(N);

      logic [N-1:0][63:0] data_q;
      logic [N-1:0][7:0]  keep_q;
      logic [IW-1:0]      idx_q;    // where the next beat goes
      logic               last_q;
      logic               full_q;
      logic               s_fire;

      assign s_tready_o = !full_q || m_tready_i;
      assign s_fire     = s_tvalid_i && s_tready_o;
      assign m_tdata_o  = data_q;
      assign m_tkeep_o  = keep_q;
      assign m_tlast_o  = last_q;
      assign m_tvalid_o = full_q;

      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          data_q <= '0;
          keep_q <= '0;
          idx_q  <= '0;
          last_q <= 1'b0;
          full_q <= 1'b0;
        end else begin
          if (full_q && m_tready_i) full_q <= 1'b0;
          if (s_fire) begin
            if (idx_q == '0) keep_q <= '0;
            data_q[idx_q] <= s_tdata_i;
            keep_q[idx_q] <= s_tkeep_i;
            last_q        <= s_tlast_i;
            full_q        <= s_tlast_i || (idx_q == IW'(N - 1));
            idx_q         <= s_tlast_i ? '0 : idx_q + 1'b1;
          end
        end
      end
    end
  endgenerate

endmodule : rivet_tl_tx_pack

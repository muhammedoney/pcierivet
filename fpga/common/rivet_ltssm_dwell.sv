// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Cycles the LTSSM has spent without a break in the states LO..HI. Reads 0
// outside the range and saturates at all ones, so an ILA trigger on all ones
// catches a link that stays in Polling or Configuration far past the
// specification's 24 ms and 48 ms timeouts (2^24 pclk is 67 ms at 250 MHz,
// 134 ms at 125 MHz). Debug only: nothing in the controller reads it.

module rivet_ltssm_dwell #(
  parameter logic [5:0]  LO = 6'h02,
  parameter logic [5:0]  HI = 6'h04,
  parameter int unsigned W  = 24
) (
  input  logic         clk_i,
  input  logic         rst_ni,
  input  logic [5:0]   ltssm_i,
  output logic [W-1:0] cnt_o
);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)
      cnt_o <= '0;
    else if ((ltssm_i < LO) || (ltssm_i > HI))
      cnt_o <= '0;
    else if (cnt_o != {W{1'b1}})
      cnt_o <= cnt_o + 1'b1;
  end

endmodule

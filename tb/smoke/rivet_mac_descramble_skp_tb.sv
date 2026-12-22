// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Descrambler around SKP sets of every length a PHY elastic buffer can leave
// (COM and 1 to 5 SKP, 4.2.7), with COM on either symbol of the 16-bit word.
// Data starts right after the set and must descramble from its first symbol.
// The K symbol that starts a packet may come first.

`timescale 1ns/1ps

module rivet_mac_descramble_skp_tb;
  import rivet_pkg::*;

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic [15:0] d = '0, q;
  logic [1:0]  k = '0, qk;
  logic        v = 1'b0, qv;
  always #2 clk = ~clk;

  rivet_mac_descrambler #(.LANES (1), .PIPE_DATA_WIDTH (16)) u_dut (
    .pclk_i (clk), .rst_ni (rst_n), .rate_i (RIVET_PIPE_RATE_GEN2),
    .data_i (d), .datak_i (k), .valid_i (v), .lane_en_i (1'b1),
    .os_block_i (1'b0), .block_start_i (1'b0),
    .data_o (q), .datak_o (qk), .valid_o (qv), .os_block_o (), .block_start_o ()
  );

  // {K, symbol}: what is sent, and what must come out.
  logic [8:0]  plain [$], want [$];
  logic [15:0] lfsr;
  int          errors = 0;
  int          n_out = 0;

  task automatic put(input logic is_k, input logic [7:0] s);
    plain.push_back({is_k, s});
    want.push_back({is_k, s});
  endtask

  // Scramble as a transmitter does: COM seeds, SKP holds, K is sent as it is.
  task automatic next_sym(output logic [8:0] w);
    logic [23:0] st;
    w = plain.pop_front();
    if (w == {1'b1, RIVET_SYM_COM})
      lfsr = RIVET_LFSR_SEED;
    else if (w != {1'b1, RIVET_SYM_SKP}) begin
      st   = rivet_lfsr_step(lfsr);
      lfsr = st[23:8];
      if (!w[8]) w[7:0] = w[7:0] ^ st[7:0];
    end
  endtask

  always @(posedge clk) if (rst_n && qv)
    for (int s = 0; s < 2; s++) begin
      logic [8:0] w;
      w = want.pop_front();
      if ({qk[s], q[8*s +: 8]} !== w) begin
        errors++;
        if (errors <= 10)
          $display("FAIL: symbol %0d: got %03h, expected %03h", n_out, {qk[s], q[8*s +: 8]}, w);
      end
      n_out++;
    end

  initial begin
    lfsr = RIVET_LFSR_SEED;
    repeat (4) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    for (int phase = 0; phase < 2; phase++)
      for (int stp = 0; stp < 2; stp++)
        for (int n = 1; n <= 5; n++) begin
          // Put COM on the wanted symbol of the word.
          put(1'b0, 8'h00);
          while ((plain.size() % 2) != phase) put(1'b0, 8'h00);
          put(1'b1, RIVET_SYM_COM);
          repeat (n) put(1'b1, RIVET_SYM_SKP);
          if (stp) put(1'b1, RIVET_SYM_STP);
          for (int i = 0; i < 20; i++) put(1'b0, 8'hA0 + 8'(i));
        end
    if ((plain.size() % 2) != 0) put(1'b0, 8'h00);
    while (plain.size() != 0) begin
      logic [8:0] a, b;
      next_sym(a);
      next_sym(b);
      @(negedge clk);
      v = 1'b1;
      d = {b[7:0], a[7:0]};
      k = {b[8], a[8]};
    end
    @(negedge clk) v = 1'b0;
    repeat (4) @(posedge clk);
    if (want.size() != 0) errors++;
    if (errors != 0) $fatal(1, "FAIL: rivet_mac_descramble_skp_tb (%0d of %0d symbols)", errors, n_out);
    $display("PASS: rivet_mac_descramble_skp_tb (%0d symbols)", n_out);
    $finish;
  end
endmodule : rivet_mac_descramble_skp_tb

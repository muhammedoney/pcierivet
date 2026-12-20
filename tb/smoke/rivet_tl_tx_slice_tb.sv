// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// rivet_tl_tx_slice: random valid on the input, random ready on the output.
// Every beat must come out once, in order, with data, keep and last intact;
// and with the output always ready, one beat per cycle must get through.

`timescale 1ns/1ps

module rivet_tl_tx_slice_tb;
  localparam int unsigned N = 4000;

  logic        clk;
  logic        rst_n;
  logic [63:0] s_d, m_d;
  logic [7:0]  s_k, m_k;
  logic        s_l, s_v, s_r, m_l, m_v, m_r;

  rivet_tl_tx_slice #(.DATA_W(64), .KEEP_W(8)) dut (
    .clk_i (clk), .rst_ni (rst_n),
    .s_tdata_i (s_d), .s_tkeep_i (s_k), .s_tlast_i (s_l),
    .s_tvalid_i (s_v), .s_tready_o (s_r),
    .m_tdata_o (m_d), .m_tkeep_o (m_k), .m_tlast_o (m_l),
    .m_tvalid_o (m_v), .m_tready_i (m_r)
  );

  always #2 clk = ~clk;

  function automatic logic [72:0] beat(input int unsigned i);
    return {i[0] ^ i[3], 8'(i * 37 + 1), 32'(i * 32'h9E37_79B9), 32'(i)};
  endfunction

  int unsigned sent, got, errors, cyc, phase;
  int unsigned seed;

  function automatic bit coin(input int unsigned pct);
    seed = seed * 1103515245 + 12345;
    return ((seed >> 16) % 100) < pct;
  endfunction

  initial begin
    clk = 1'b0; rst_n = 1'b0; seed = 7;
    sent = 0; got = 0; errors = 0; phase = 0;
    s_v = 1'b0; s_d = '0; s_k = '0; s_l = 1'b0; m_r = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
  end

  // Input: hold a beat until it is taken, then maybe present the next.
  always @(posedge clk) begin
    if (rst_n) begin
      if (s_v && s_r) sent <= sent + 1;
      if (!s_v || s_r) begin
        automatic int unsigned nxt = (s_v && s_r) ? sent + 1 : sent;
        if ((nxt < N) && ((phase == 1) || coin(70))) begin
          s_v <= 1'b1;
          {s_l, s_k, s_d} <= beat(nxt);
        end else begin
          s_v <= 1'b0;
        end
      end
    end
  end

  // Output: random ready in phase 0, always ready in phase 1.
  always @(posedge clk) begin
    if (rst_n) begin
      m_r <= (phase == 1) ? 1'b1 : coin(60);
      if (m_v && m_r) begin
        if ({m_l, m_k, m_d} !== beat(got)) begin
          errors <= errors + 1;
          if (errors < 5)
            $display("ERROR beat %0d: got %h expected %h", got, {m_l, m_k, m_d}, beat(got));
        end
        got <= got + 1;
      end
    end
  end

  initial begin
    int unsigned g0, c0;
    wait (rst_n);
    // Phase 0: random traffic on both sides.
    for (cyc = 0; (cyc < 100000) && (got < N / 2); cyc++) @(posedge clk);
    // Phase 1: input always valid, output always ready: one beat a cycle.
    phase = 1;
    repeat (8) @(posedge clk);
    g0 = got;
    repeat (200) @(posedge clk);
    if ((got - g0) < 199) begin
      $display("ERROR throughput: %0d beats in 200 cycles", got - g0);
      errors++;
    end
    for (cyc = 0; (cyc < 100000) && (got < N); cyc++) @(posedge clk);
    repeat (4) @(posedge clk);
    if (got != N) begin
      $display("ERROR only %0d of %0d beats came out", got, N);
      errors++;
    end
    if (m_v) begin
      $display("ERROR a beat is still valid after the last one");
      errors++;
    end
    if (errors == 0) $display("PASS: rivet_tl_tx_slice_tb (%0d beats)", got);
    else             $fatal(1, "FAIL: rivet_tl_tx_slice_tb (%0d errors)", errors);
    $finish;
  end
endmodule

// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// rivet_ltssm_dwell: counts pclk cycles while the LTSSM stays in [LO, HI],
// saturates at all ones, and reads 0 outside the range.

`timescale 1ns/1ps

module rivet_ltssm_dwell_tb;
  localparam int unsigned W = 4;   // small so saturation is reached quickly

  logic clk = 1'b0;
  always #2.0 clk = ~clk;

  logic         rst_n;
  logic [5:0]   ltssm;
  logic [W-1:0] cnt;

  rivet_ltssm_dwell #(.LO(6'h02), .HI(6'h04), .W(W)) dut (
    .clk_i(clk), .rst_ni(rst_n), .ltssm_i(ltssm), .cnt_o(cnt)
  );

  int errors = 0;

  task automatic expect_cnt(input string what, input logic [W-1:0] exp);
    if (cnt !== exp) begin
      $display("ERROR: %s: cnt %0d, expected %0d", what, cnt, exp);
      errors++;
    end
  endtask

  task automatic stay(input logic [5:0] s, input int n);
    ltssm <= s;
    repeat (n) @(posedge clk);
    #0.1;
  endtask

  initial begin
    rst_n = 1'b0;
    ltssm = 6'h00;
    repeat (3) @(posedge clk);
    #0.1 expect_cnt("in reset", 0);
    rst_n = 1'b1;

    stay(6'h01, 5);  expect_cnt("below the range", 0);
    stay(6'h02, 3);  expect_cnt("3 cycles at LO", 3);
    stay(6'h04, 2);  expect_cnt("moving inside the range keeps counting", 5);
    stay(6'h05, 1);  expect_cnt("leaving the range clears", 0);
    stay(6'h03, 40); expect_cnt("saturates", {W{1'b1}});
    stay(6'h03, 5);  expect_cnt("stays saturated", {W{1'b1}});
    stay(6'h10, 1);  expect_cnt("above the range clears", 0);
    stay(6'h02, 2);
    rst_n = 1'b0;
    #0.1 expect_cnt("asynchronous reset", 0);

    if (errors != 0) $fatal(1, "FAIL: rivet_ltssm_dwell_tb (%0d errors)", errors);
    $display("PASS: rivet_ltssm_dwell_tb");
    $finish;
  end
endmodule

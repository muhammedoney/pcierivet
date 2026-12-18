// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Completer Completion in the PG213 dword-aligned layout at 64 and 256
// bits: a 3-DW descriptor, then the payload from DW3 of the first beat.
// Checks the completion bytes on the wire. The expected header is built
// here from the descriptor, not by the RTL.

`timescale 1ns/1ps

module rivet_tl_cc_pg213_tb #(
  parameter int unsigned W = 64
);
  import rivet_pkg::*;

  localparam int unsigned WD = W / 32;
  // Captured bus/device of the function (a value other than the reset 0000).
  localparam logic [15:0] OWN_ID = 16'h5A28;

  logic clk, rst_n;
  logic [W-1:0]  cc_d;
  logic [WD-1:0] cc_k;
  logic          cc_l, cc_v, cc_r;
  logic [63:0]   tx_d;
  logic [7:0]    tx_k;
  logic          tx_l, tx_v, tx_r;
  logic          acc;
  logic [7:0]    h0;
  logic [9:0]    ln;

  generate
    if (W == 64) begin : g64
      rivet_tl_cc u_cc (
        .clk_i(clk), .rst_ni(rst_n), .own_id_i(OWN_ID),
        .s_axis_cc_tdata(cc_d), .s_axis_cc_tkeep(cc_k), .s_axis_cc_tlast(cc_l),
        .s_axis_cc_tvalid(cc_v), .s_axis_cc_tready(cc_r), .s_axis_cc_tuser('0),
        .tx_tdata_o(tx_d), .tx_tkeep_o(tx_k), .tx_tlast_o(tx_l),
        .tx_tvalid_o(tx_v), .tx_tready_i(tx_r),
        .tx_accept_o(acc), .tx_hdr0_o(h0), .tx_len_dw_o(ln)
      );
    end else begin : g256
      rivet_tl_cc256 u_cc (
        .clk_i(clk), .rst_ni(rst_n), .own_id_i(OWN_ID),
        .s_axis_cc_tdata(cc_d), .s_axis_cc_tkeep(cc_k), .s_axis_cc_tlast(cc_l),
        .s_axis_cc_tvalid(cc_v), .s_axis_cc_tready(cc_r), .s_axis_cc_tuser('0),
        .tx_tdata_o(tx_d), .tx_tkeep_o(tx_k), .tx_tlast_o(tx_l),
        .tx_tvalid_o(tx_v), .tx_tready_i(tx_r),
        .tx_accept_o(acc), .tx_hdr0_o(h0), .tx_len_dw_o(ln)
      );
    end
  endgenerate

  initial clk = 1'b0;
  always #4 clk = ~clk;

  logic [15:0] lfsr;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) lfsr <= 16'h1D0F;
    else        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
  assign tx_r = lfsr[1] | lfsr[4];

  // ---- capture the wire side ----
  typedef logic [7:0] bytes_t[$];
  bytes_t      got_q[$];
  logic [7:0]  cur[$];
  int unsigned errs;

  always @(posedge clk) begin
    if (rst_n && tx_v && tx_r) begin
      if (!tx_l && (tx_k != 8'hFF)) begin
        $display("ERROR: W=%0d wire beat not last but tkeep=%b", W, tx_k);
        errs++;
      end
      for (int b = 0; b < 8; b++)
        if (tx_k[b]) cur.push_back(tx_d[8*b +: 8]);
      if (tx_l) begin
        got_q.push_back(cur);
        cur.delete();
      end
    end
  end

  // ---- stimulus ----
  logic [7:0] cc_b[$];      // descriptor + payload, in AXI byte order
  bytes_t     exp_q[$];

  task automatic build(input int unsigned dw, input logic [2:0] status,
                       input logic [12:0] bc, input logic [6:0] la,
                       input logic [15:0] rid, input logic [7:0] tag,
                       input bit cid_en, input logic [15:0] cid,
                       input logic [2:0] tc, input logic [2:0] attr, input bit ep);
    logic [31:0] dw0, dw1, dw2;
    logic [9:0]  len10;
    logic [15:0] wcid;
    logic [7:0]  e[$];
    len10 = (dw >= 1024) ? 10'd0 : 10'(dw);
    dw0 = {3'b000, bc, 6'b0, 2'b00, 1'b0, la};
    dw1 = {rid, 1'b0, ep, status, 11'(dw)};
    dw2 = {1'b0, attr, tc, cid_en, cid, tag};
    cc_b.delete();
    for (int b = 0; b < 4; b++) cc_b.push_back(dw0[8*b +: 8]);
    for (int b = 0; b < 4; b++) cc_b.push_back(dw1[8*b +: 8]);
    for (int b = 0; b < 4; b++) cc_b.push_back(dw2[8*b +: 8]);
    for (int unsigned i = 0; i < 4 * dw; i++) cc_b.push_back(tag ^ 8'(i * 3));

    wcid = cid_en ? cid : OWN_ID;
    e.push_back((dw != 0) ? RIVET_TLP_B0_CPLD : RIVET_TLP_B0_CPL);
    e.push_back({1'b0, tc, 1'b0, attr[2], 2'b00});
    e.push_back({1'b0, ep, attr[1:0], 2'b00, len10[9:8]});
    e.push_back(len10[7:0]);
    e.push_back(wcid[15:8]);
    e.push_back(wcid[7:0]);
    e.push_back({status, 1'b0, bc[11:8]});
    e.push_back(bc[7:0]);
    e.push_back(rid[15:8]);
    e.push_back(rid[7:0]);
    e.push_back(tag);
    e.push_back({1'b0, la});
    for (int unsigned i = 12; i < cc_b.size(); i++) e.push_back(cc_b[i]);
    exp_q.push_back(e);
  endtask

  task automatic send_cc();
    int unsigned n;
    n = cc_b.size();
    for (int unsigned o = 0; o < n; o += W / 8) begin
      @(negedge clk);
      cc_d = '0;
      cc_k = '0;
      for (int unsigned d = 0; d < WD; d++)
        if (o + 4 * d < n) begin
          for (int b = 0; b < 4; b++) cc_d[32*d + 8*b +: 8] = cc_b[o + 4*d + b];
          cc_k[d] = 1'b1;
        end
      cc_l = (o + W / 8 >= n);
      cc_v = 1'b1;
      #1;
      while (!cc_r) @(negedge clk);
    end
    @(negedge clk);
    cc_v = 1'b0;
    cc_l = 1'b0;
  endtask

  initial begin
    rst_n = 1'b0;
    cc_d = '0; cc_k = '0; cc_l = 1'b0; cc_v = 1'b0;
    errs = 0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    build(1, 3'b000, 13'd4, 7'h10, 16'h0100, 8'h23, 1'b0, 16'h0000, 3'd0, 3'b000, 1'b0);
    send_cc();
    build(4, 3'b000, 13'd16, 7'h20, 16'h0100, 8'h24, 1'b0, 16'h0000, 3'd0, 3'b000, 1'b0);
    send_cc();
    build(0, 3'b001, 13'd4, 7'h00, 16'h0200, 8'h25, 1'b0, 16'h0000, 3'd0, 3'b000, 1'b0);
    send_cc();
    build(9, 3'b000, 13'd34, 7'h02, 16'h0100, 8'h26, 1'b1, 16'h1234, 3'd2, 3'b011, 1'b0);
    send_cc();
    build(33, 3'b000, 13'd132, 7'h00, 16'h0100, 8'h27, 1'b0, 16'h0000, 3'd0, 3'b000, 1'b1);
    send_cc();
    build(2, 3'b000, 13'd8, 7'h08, 16'h0100, 8'h28, 1'b0, 16'h0000, 3'd0, 3'b000, 1'b0);
    send_cc();

    for (int c = 0; c < 4000 && got_q.size() < exp_q.size(); c++) @(posedge clk);
    if (got_q.size() != exp_q.size()) begin
      $display("ERROR: W=%0d %0d completions on the wire, expected %0d", W, got_q.size(), exp_q.size());
      errs++;
    end
    foreach (exp_q[p]) begin
      if (p >= got_q.size()) break;
      if (got_q[p].size() != exp_q[p].size()) begin
        $display("ERROR: W=%0d completion %0d: %0d bytes, expected %0d",
                 W, p, got_q[p].size(), exp_q[p].size());
        errs++;
      end
      for (int unsigned i = 0; i < exp_q[p].size() && i < got_q[p].size(); i++)
        if (got_q[p][i] !== exp_q[p][i]) begin
          if (errs < 16)
            $display("ERROR: W=%0d completion %0d byte %0d = %02h, expected %02h",
                     W, p, i, got_q[p][i], exp_q[p][i]);
          errs++;
        end
    end

    if (errs != 0) begin
      $display("FAIL: rivet_tl_cc_pg213_tb W=%0d, %0d errors", W, errs);
      $fatal(1);
    end
    $display("PASS: rivet_tl_cc_pg213_tb W=%0d", W);
    $finish;
  end

  initial begin
    #400000;
    $display("FAIL: timeout cc_pg213 tb W=%0d", W);
    $fatal(1);
  end
endmodule : rivet_tl_cc_pg213_tb

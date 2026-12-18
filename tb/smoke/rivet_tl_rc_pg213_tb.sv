// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Requester Completion against the PG213 dword-aligned layout at 64, 128
// and 256 bits: a 3-DW descriptor, then the payload from DW3 of the first
// beat, dense beats, tkeep per dword, is_sof_0 on the first beat. The
// expected descriptor is built here from the wire header, not by the RTL.

`timescale 1ns/1ps

module rivet_tl_rc_pg213_tb #(
  parameter int unsigned W = 64
);
  import rivet_pkg::*;

  localparam int unsigned WB = W / 8;
  localparam int unsigned WD = W / 32;

  logic clk, rst_n;
  logic [W-1:0]  rx_d;
  logic [WB-1:0] rx_k;
  logic          rx_l, rx_v, rx_r;
  logic [W-1:0]  rc_d;
  logic [WD-1:0] rc_k;
  logic          rc_l, rc_v, rc_r;
  logic [74:0]   rc_u;
  logic          acc, tag_free;
  logic [7:0]    h0;
  logic [9:0]    ln;

  generate
    if (W == 64) begin : g64
      rivet_tl_rc #(.DATA_W(64)) u_rc (
        .clk_i(clk), .rst_ni(rst_n),
        .rx_tdata_i(rx_d), .rx_tkeep_i(rx_k), .rx_tlast_i(rx_l),
        .rx_tvalid_i(rx_v), .rx_tready_o(rx_r),
        .m_axis_rc_tdata(rc_d), .m_axis_rc_tkeep(rc_k), .m_axis_rc_tlast(rc_l),
        .m_axis_rc_tvalid(rc_v), .m_axis_rc_tready(rc_r), .m_axis_rc_tuser(rc_u),
        .rx_accept_o(acc), .rx_hdr0_o(h0), .rx_len_dw_o(ln), .tag_free_o(tag_free),
        .rx_abort_i(1'b0)
      );
    end else if (W == 128) begin : g128
      rivet_tl_rc_wide #(.DATA_W(128)) u_rc (
        .clk_i(clk), .rst_ni(rst_n),
        .rx_tdata_i(rx_d), .rx_tkeep_i(rx_k), .rx_tlast_i(rx_l),
        .rx_tvalid_i(rx_v), .rx_abort_i(1'b0), .rx_tready_o(rx_r),
        .m_axis_rc_tdata(rc_d), .m_axis_rc_tkeep(rc_k), .m_axis_rc_tlast(rc_l),
        .m_axis_rc_tvalid(rc_v), .m_axis_rc_tready(rc_r), .m_axis_rc_tuser(rc_u),
        .rx_accept_o(acc), .rx_hdr0_o(h0), .rx_len_dw_o(ln), .tag_free_o(tag_free)
      );
    end else begin : g256
      rivet_tl_rc_wide #(.DATA_W(256)) u_rc (
        .clk_i(clk), .rst_ni(rst_n),
        .rx_tdata_i(rx_d), .rx_tkeep_i(rx_k), .rx_tlast_i(rx_l),
        .rx_tvalid_i(rx_v), .rx_abort_i(1'b0), .rx_tready_o(rx_r),
        .m_axis_rc_tdata(rc_d), .m_axis_rc_tkeep(rc_k), .m_axis_rc_tlast(rc_l),
        .m_axis_rc_tvalid(rc_v), .m_axis_rc_tready(rc_r), .m_axis_rc_tuser(rc_u),
        .rx_accept_o(acc), .rx_hdr0_o(h0), .rx_len_dw_o(ln), .tag_free_o(tag_free)
      );
    end
  endgenerate

  initial clk = 1'b0;
  always #4 clk = ~clk;

  // Random back-pressure on the user side.
  logic [15:0] lfsr;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) lfsr <= 16'hACE1;
    else        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
  assign rc_r = lfsr[0] | lfsr[3];

  // ---- capture ----
  logic [7:0]  got[$];
  int unsigned beats, errs, pkts_done;
  bit          in_pkt;

  always @(posedge clk) begin
    if (rst_n && rc_v && rc_r) begin
      if (!in_pkt && !rc_u[32]) begin
        $display("ERROR: W=%0d first beat of a completion without is_sof_0", W);
        errs++;
      end
      if (in_pkt && rc_u[32]) begin
        $display("ERROR: W=%0d is_sof_0 inside a completion", W);
        errs++;
      end
      if (!rc_l && (rc_k != '1)) begin
        $display("ERROR: W=%0d beat %0d not last but tkeep=%b", W, beats, rc_k);
        errs++;
      end
      for (int d = 0; d < WD; d++)
        if (rc_k[d])
          for (int b = 0; b < 4; b++) got.push_back(rc_d[32*d + 8*b +: 8]);
      beats++;
      in_pkt = !rc_l;
      if (rc_l) pkts_done++;
    end
  end

  // ---- stimulus helpers ----
  logic [7:0] wire_b[$];
  logic [7:0] exp_b[$];

  // b1: {R, TC[2:0], R, Attr[2], R, TH}; b2: {TD, EP, Attr[1:0], AT, Len[9:8]}
  task automatic build_cpl(input bit with_data, input int unsigned dw,
                           input logic [2:0] status, input logic [11:0] bc,
                           input logic [6:0] la, input logic [7:0] tag,
                           input logic [2:0] tc, input logic [2:0] attr,
                           input bit ep);
    logic [9:0]  len10;
    logic [12:0] bc13;
    logic [10:0] dwc;
    logic [3:0]  err;
    bit          done_req;
    logic [31:0] dw0, dw1, dw2;
    logic [15:0] rid, cid;
    rid   = 16'h0100;
    cid   = 16'h0001;
    len10 = with_data ? ((dw >= 1024) ? 10'd0 : 10'(dw)) : 10'd0;
    wire_b.delete();
    wire_b.push_back(with_data ? RIVET_TLP_B0_CPLD : RIVET_TLP_B0_CPL);
    wire_b.push_back({1'b0, tc, 1'b0, attr[2], 2'b00});
    wire_b.push_back({1'b0, ep, attr[1:0], 2'b00, len10[9:8]});
    wire_b.push_back(len10[7:0]);
    wire_b.push_back(cid[15:8]);
    wire_b.push_back(cid[7:0]);
    wire_b.push_back({status, 1'b0, bc[11:8]});
    wire_b.push_back(bc[7:0]);
    wire_b.push_back(rid[15:8]);
    wire_b.push_back(rid[7:0]);
    wire_b.push_back(tag);
    wire_b.push_back({1'b0, la});
    if (with_data)
      for (int unsigned i = 0; i < 4 * dw; i++) wire_b.push_back(tag ^ 8'(i));

    bc13     = (bc == 12'd0) ? 13'd4096 : {1'b0, bc};
    dwc      = with_data ? 11'(dw) : 11'd0;
    err      = ep ? 4'b0001 : ((status != 3'b000) ? 4'b0010 : 4'b0000);
    done_req = !with_data || ((32'(bc13) + 32'(la[1:0])) <= 4 * dw);
    dw0 = {1'b0, done_req, 1'b0, bc13, err, 5'b0, la};
    dw1 = {rid, 1'b0, ep, status, dwc};
    dw2 = {1'b0, attr, tc, 1'b0, cid, tag};
    exp_b.delete();
    for (int b = 0; b < 4; b++) exp_b.push_back(dw0[8*b +: 8]);
    for (int b = 0; b < 4; b++) exp_b.push_back(dw1[8*b +: 8]);
    for (int b = 0; b < 4; b++) exp_b.push_back(dw2[8*b +: 8]);
    for (int unsigned i = 12; i < wire_b.size(); i++) exp_b.push_back(wire_b[i]);
  endtask

  task automatic send_wire();
    int unsigned n;
    n = wire_b.size();
    for (int unsigned o = 0; o < n; o += WB) begin
      @(negedge clk);
      rx_d = '0;
      rx_k = '0;
      for (int unsigned b = 0; b < WB; b++)
        if (o + b < n) begin
          rx_d[8*b +: 8] = wire_b[o + b];
          rx_k[b] = 1'b1;
        end
      rx_l = (o + WB >= n);
      rx_v = 1'b1;
      #1;
      while (!rx_r) @(negedge clk);
    end
    @(negedge clk);
    rx_v = 1'b0;
    rx_l = 1'b0;
  endtask

  task automatic check_one(input string name);
    int unsigned want;
    want = pkts_done + 1;
    got.delete();
    send_wire();
    for (int c = 0; c < 2000 && pkts_done < want; c++) @(posedge clk);
    if (pkts_done < want) begin
      $display("ERROR: W=%0d %s: no completion on RC", W, name);
      errs++;
      return;
    end
    if (got.size() != exp_b.size()) begin
      $display("ERROR: W=%0d %s: %0d RC bytes, expected %0d", W, name, got.size(), exp_b.size());
      errs++;
    end
    for (int unsigned i = 0; i < exp_b.size() && i < got.size(); i++)
      if (got[i] !== exp_b[i]) begin
        if (errs < 12)
          $display("ERROR: W=%0d %s: RC byte %0d = %02h, expected %02h (DW%0d)",
                 W, name, i, got[i], exp_b[i], i / 4);
        errs++;
      end
  endtask

  initial begin
    rst_n = 1'b0;
    rx_d = '0; rx_k = '0; rx_l = 1'b0; rx_v = 1'b0;
    beats = 0; errs = 0; pkts_done = 0; in_pkt = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    build_cpl(1, 1, 3'b000, 12'd4, 7'h10, 8'h55, 3'd0, 3'b000, 1'b0);
    check_one("CplD 1 DW");
    build_cpl(1, 7, 3'b000, 12'd28, 7'h20, 8'h56, 3'd3, 3'b110, 1'b0);
    check_one("CplD 7 DW, TC 3, IDO+RO");
    build_cpl(0, 0, 3'b001, 12'd4, 7'h00, 8'h57, 3'd0, 3'b000, 1'b0);
    check_one("Cpl UR, no data");
    build_cpl(1, 16, 3'b000, 12'd256, 7'h40, 8'h58, 3'd0, 3'b000, 1'b0);
    check_one("CplD 16 DW, first of a split read");
    build_cpl(1, 2, 3'b000, 12'd8, 7'h04, 8'h59, 3'd0, 3'b000, 1'b1);
    check_one("CplD 2 DW, poisoned");
    build_cpl(1, 9, 3'b000, 12'd34, 7'h02, 8'h5A, 3'd0, 3'b000, 1'b0);
    check_one("CplD 9 DW, lower address 2");

    if (errs != 0) begin
      $display("FAIL: rivet_tl_rc_pg213_tb W=%0d, %0d errors", W, errs);
      $fatal(1);
    end
    $display("PASS: rivet_tl_rc_pg213_tb W=%0d", W);
    $finish;
  end

  initial begin
    #400000;
    $error("timeout rc_pg213 tb W=%0d", W);
    $fatal(1);
  end
endmodule : rivet_tl_rc_pg213_tb

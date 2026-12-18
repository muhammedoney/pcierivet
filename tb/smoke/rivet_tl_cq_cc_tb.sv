// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Mem32 → CQ → PIO app → CC → CplD loopback.

`timescale 1ns/1ps

module rivet_tl_cq_cc_tb;
  import rivet_pkg::*;

  logic clk, rst_n;

  // Fake TLP stream into CQ
  logic [63:0] rx_d;
  logic [7:0]  rx_k;
  logic        rx_l, rx_v, rx_r;

  logic [63:0] cq_tdata, cc_tdata, cc_to_dll_d;
  logic [1:0]  cq_tkeep, cc_tkeep;
  logic        cq_tlast, cq_tvalid, cq_tready;
  logic        cc_tlast, cc_tvalid;
  logic [3:0]  cc_tready;
  logic [87:0] cq_tuser;
  logic [32:0] cc_tuser;
  logic [7:0]  cc_dll_k;
  logic        cc_dll_l, cc_dll_v, cc_dll_r;
  logic        rx_acc, tx_acc;
  logic [7:0]  rx_h0, tx_h0;
  logic [9:0]  rx_ln, tx_ln;
  logic [5:0]  np_cnt;

  rivet_tl_cq u_cq (
    .clk_i(clk), .rst_ni(rst_n),
    .rx_tdata_i(rx_d), .rx_tkeep_i(rx_k), .rx_tlast_i(rx_l),
    .rx_tvalid_i(rx_v), .rx_tready_o(rx_r),
    .bar0_base_i(32'h0000_0000), .bar0_mask_i(RIVET_CFG_BAR0_MASK),
    .bar0_mem_en_i(1'b1),
    .cq_np_req_i(2'b01), .cq_np_req_count_o(np_cnt),
    .m_axis_cq_tdata(cq_tdata), .m_axis_cq_tkeep(cq_tkeep),
    .m_axis_cq_tlast(cq_tlast), .m_axis_cq_tvalid(cq_tvalid),
    .m_axis_cq_tready(cq_tready), .m_axis_cq_tuser(cq_tuser),
    .rx_accept_o(rx_acc), .rx_hdr0_o(rx_h0), .rx_len_dw_o(rx_ln)
  );

  rivet_tl_pio_app u_pio (
    .clk_i(clk), .rst_ni(rst_n),
    .m_axis_cq_tdata(cq_tdata), .m_axis_cq_tkeep(cq_tkeep),
    .m_axis_cq_tlast(cq_tlast), .m_axis_cq_tvalid(cq_tvalid),
    .m_axis_cq_tready(cq_tready), .m_axis_cq_tuser(cq_tuser),
    .s_axis_cc_tdata(cc_tdata), .s_axis_cc_tkeep(cc_tkeep),
    .s_axis_cc_tlast(cc_tlast), .s_axis_cc_tvalid(cc_tvalid),
    .s_axis_cc_tready(cc_tready), .s_axis_cc_tuser(cc_tuser)
  );

  rivet_tl_cc u_cc (
    .clk_i(clk), .rst_ni(rst_n), .own_id_i(16'h0000),
    .s_axis_cc_tdata(cc_tdata), .s_axis_cc_tkeep(cc_tkeep),
    .s_axis_cc_tlast(cc_tlast), .s_axis_cc_tvalid(cc_tvalid),
    .s_axis_cc_tready(cc_tready[0]), .s_axis_cc_tuser(cc_tuser),
    .tx_tdata_o(cc_to_dll_d), .tx_tkeep_o(cc_dll_k),
    .tx_tlast_o(cc_dll_l), .tx_tvalid_o(cc_dll_v), .tx_tready_i(cc_dll_r),
    .tx_accept_o(tx_acc), .tx_hdr0_o(tx_h0), .tx_len_dw_o(tx_ln)
  );

  assign cc_tready[3:1] = '0;
  assign cc_dll_r = 1'b1;

  initial clk = 1'b0;
  always #4 clk = ~clk;

  // Wire TLP bytes, 8 per beat, byte 0 first.
  logic [7:0] wb[$];

  task automatic drive_wire();
    for (int unsigned o = 0; o < wb.size(); o += 8) begin
      @(negedge clk);
      rx_d = '0;
      rx_k = '0;
      for (int unsigned b = 0; b < 8; b++)
        if (o + b < wb.size()) begin
          rx_d[8*b +: 8] = wb[o + b];
          rx_k[b] = 1'b1;
        end
      rx_l = (o + 8 >= wb.size());
      rx_v = 1'b1;
      #1;
      while (!rx_r) @(negedge clk);
    end
    @(negedge clk);
    rx_v = 1'b0;
    rx_l = 1'b0;
  endtask

  // Mem32 request from requester 0x0100 (bus 1): bytes 4-5 are the ID.
  // is64: a 4-DW header with address bits [63:32] = 0.
  task automatic mem32(input bit wr, input int unsigned dw, input logic [31:0] addr,
                       input logic [7:0] tag, input bit is64 = 1'b0,
                       input logic [31:0] base = 32'h1111_1111);
    wb.delete();
    wb.push_back(is64 ? (wr ? RIVET_TLP_B0_MEMWR64 : RIVET_TLP_B0_MEMRD64)
                      : (wr ? RIVET_TLP_B0_MEMWR32 : RIVET_TLP_B0_MEMRD32));
    wb.push_back(8'h00);
    wb.push_back(8'h00);
    wb.push_back(8'(dw));
    wb.push_back(8'h01);
    wb.push_back(8'h00);
    wb.push_back(tag);
    wb.push_back((dw > 1) ? 8'hFF : 8'h0F);
    if (is64) repeat (4) wb.push_back(8'h00);
    wb.push_back(addr[31:24]);
    wb.push_back(addr[23:16]);
    wb.push_back(addr[15:8]);
    wb.push_back(addr[7:0]);
    if (wr)
      for (int unsigned d = 0; d < dw; d++) begin
        automatic logic [31:0] v = base * (d + 1);
        for (int b = 0; b < 4; b++) wb.push_back(v[8*b +: 8]);
      end
    drive_wire();
  endtask

  // PG213 CQ descriptor DW2/DW3 of the read: requester ID at [31:16], tag at [39:32].
  int unsigned cq_beat;
  logic [63:0] cq_desc1;
  always @(posedge clk) begin
    if (rst_n && cq_tvalid && cq_tready) begin
      if (cq_beat == 1) cq_desc1 <= cq_tdata;
      cq_beat <= cq_tlast ? 0 : cq_beat + 1;
    end
  end

  logic [7:0] cpl[$];
  bit         cpl_done;
  always @(posedge clk) begin
    if (rst_n && cc_dll_v && cc_dll_r) begin
      for (int b = 0; b < 8; b++)
        if (cc_dll_k[b]) cpl.push_back(cc_to_dll_d[8*b +: 8]);
      if (cc_dll_l) cpl_done <= 1'b1;
    end
  end

  int unsigned errs;
  task automatic expect8(input string what, input logic [7:0] got, input logic [7:0] exp);
    if (got !== exp) begin
      $display("ERROR: %s = %02h, expected %02h", what, got, exp);
      errs++;
    end
  endtask

  initial begin
    rst_n = 1'b0;
    rx_v = 1'b0; rx_l = 1'b0; rx_d = '0; rx_k = '0;
    cq_beat = 0; cpl_done = 1'b0; errs = 0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    // The PIO app clears its RAM after reset.
    repeat (300) @(posedge clk);

    mem32(1'b1, 4, 32'h0000_0020, 8'h22);
    repeat (8) @(posedge clk);
    cpl.delete();
    mem32(1'b0, 4, 32'h0000_0020, 8'h23);
    for (int c = 0; c < 2000 && !cpl_done; c++) @(posedge clk);

    if (cq_desc1[31:16] !== 16'h0100) begin
      $display("ERROR: CQ requester ID [31:16] = %04h, expected 0100", cq_desc1[31:16]);
      errs++;
    end
    expect8("CQ tag [39:32]", cq_desc1[39:32], 8'h23);
    if (cpl.size() != 12 + 16) begin
      $display("ERROR: completion is %0d bytes, expected 28", cpl.size());
      errs++;
    end
    if (cpl.size() >= 12) begin
      expect8("Cpl byte 0 (type)", cpl[0], RIVET_TLP_B0_CPLD);
      expect8("Cpl byte 3 (length)", cpl[3], 8'd4);
      expect8("Cpl byte 7 (byte count)", cpl[7], 8'd16);
      expect8("Cpl byte 8 (requester bus)", cpl[8], 8'h01);
      expect8("Cpl byte 9 (requester devfn)", cpl[9], 8'h00);
      expect8("Cpl byte 10 (tag)", cpl[10], 8'h23);
      expect8("Cpl byte 11 (lower address)", cpl[11], 8'h20);
    end
    for (int unsigned d = 0; d < 4 && 12 + 4 * d + 3 < cpl.size(); d++) begin
      automatic logic [31:0] v = 32'h1111_1111 * (d + 1);
      for (int b = 0; b < 4; b++)
        expect8($sformatf("Cpl data DW%0d byte %0d", d, b), cpl[12 + 4*d + b], v[8*b +: 8]);
    end

    // Mem64 write of 3 DW, read back with Mem32.
    mem32(1'b1, 3, 32'h0000_0040, 8'h24, 1'b1, 32'h0A0B_0C0D);
    repeat (8) @(posedge clk);
    cpl.delete();
    cpl_done = 1'b0;
    mem32(1'b0, 3, 32'h0000_0040, 8'h25);
    for (int c = 0; c < 2000 && !cpl_done; c++) @(posedge clk);
    if (cpl.size() != 12 + 12) begin
      $display("ERROR: Mem64 readback completion is %0d bytes, expected 24", cpl.size());
      errs++;
    end
    for (int unsigned d = 0; d < 3 && 12 + 4 * d + 3 < cpl.size(); d++) begin
      automatic logic [31:0] v = 32'h0A0B_0C0D * (d + 1);
      for (int b = 0; b < 4; b++)
        expect8($sformatf("Mem64 data DW%0d byte %0d", d, b), cpl[12 + 4*d + b], v[8*b +: 8]);
    end

    if (errs != 0) begin
      $display("FAIL: rivet_tl_cq_cc_tb, %0d errors", errs);
      $fatal(1);
    end
    $display("PASS: rivet_tl_cq_cc_tb");
    $finish;
  end

  initial begin
    #200000;
    $display("FAIL: timeout cq_cc tb");
    $fatal(1);
  end
endmodule : rivet_tl_cq_cc_tb

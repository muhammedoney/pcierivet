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
  logic        ur_req, ur_ack, ur_posted, ur_lock, sp_v;
  logic        malf;
  int unsigned malf_n;
  logic [7:0]  sp_val;
  logic [1:0]  sp_sc;
  logic [9:0]  sp_last;
  int unsigned sp_n;
  logic        poison;
  int unsigned poison_n;
  logic        pme_req, pme_ack;
  int unsigned pme_n, pme_wait;
  logic [15:0] ur_id;
  logic [7:0]  ur_tag;
  logic [11:0] ur_bc;
  logic [6:0]  ur_la;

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
    .ur_req_o(ur_req), .ur_req_id_o(ur_id), .ur_tag_o(ur_tag),
    .ur_byte_cnt_o(ur_bc), .ur_lower_addr_o(ur_la), .ur_ack_i(ur_ack),
    .ur_posted_o(ur_posted), .ur_lock_o(ur_lock),
    .slot_pwr_valid_o(sp_v), .slot_pwr_value_o(sp_val), .slot_pwr_scale_o(sp_sc),
    .poison_o(poison),
    .mps_i(3'd0), .malformed_o(malf),
    .pme_to_req_o(pme_req), .pme_to_ack_i(pme_ack),
    .rx_accept_o(rx_acc), .rx_hdr0_o(rx_h0), .rx_len_dw_o(rx_ln)
  );

  // UR completer stand-in: takes a UR request after 5 cycles.
  int unsigned ur_n, acc_n, ur_wait, up_n;
  logic [43:0] ur_last;   // {id, tag, byte count, lower address}
  logic        ur_lock_last;
  always @(posedge clk) begin
    ur_ack <= 1'b0;
    if (!rst_n) begin
      ur_wait <= 0;
    end else begin
      if (rx_acc) acc_n <= acc_n + 1;
      if (ur_posted) up_n <= up_n + 1;
      if (sp_v) begin sp_n <= sp_n + 1; sp_last <= {sp_sc, sp_val}; end
      if (poison) poison_n <= poison_n + 1;
      if (malf) malf_n <= malf_n + 1;
      // PME_TO_Ack sender stand-in: takes the request after 3 cycles.
      pme_ack <= 1'b0;
      if (pme_req && !pme_ack) begin
        if (pme_wait == 3) begin
          pme_ack  <= 1'b1;
          pme_n    <= pme_n + 1;
          pme_wait <= 0;
        end else
          pme_wait <= pme_wait + 1;
      end
      if (ur_req && !ur_ack) begin
        if (ur_wait == 5) begin
          ur_ack  <= 1'b1;
          ur_wait <= 0;
          ur_n    <= ur_n + 1;
          ur_last <= {ur_id, ur_tag, ur_bc, 1'b0, ur_la};
          ur_lock_last <= ur_lock;
        end else
          ur_wait <= ur_wait + 1;
      end
    end
  end

  logic        dbg_req, dbg_valid, dbg_clr;
  logic [5:0]  dbg_addr;
  logic [31:0] dbg_data;
  logic [4:0]  dl_event;

  rivet_tl_pio_app #(.DBG_EN(1'b1)) u_pio (
    .clk_i(clk), .rst_ni(rst_n),
    .m_axis_cq_tdata(cq_tdata), .m_axis_cq_tkeep(cq_tkeep),
    .m_axis_cq_tlast(cq_tlast), .m_axis_cq_tvalid(cq_tvalid),
    .m_axis_cq_tready(cq_tready), .m_axis_cq_tuser(cq_tuser),
    .s_axis_cc_tdata(cc_tdata), .s_axis_cc_tkeep(cc_tkeep),
    .s_axis_cc_tlast(cc_tlast), .s_axis_cc_tvalid(cc_tvalid),
    .s_axis_cc_tready(cc_tready), .s_axis_cc_tuser(cc_tuser),
    .dbg_rd_req_o(dbg_req), .dbg_rd_addr_o(dbg_addr), .dbg_rd_data_i(dbg_data),
    .dbg_rd_valid_i(dbg_valid), .dbg_clr_o(dbg_clr)
  );

  // BAR0 0x8000-0x80FF: the debug page, on the same clock as the PIO app.
  rivet_dbg_regs #(.BUILD_ID(32'h0), .BUILD_DATE(32'h0)) u_dbg (
    .pclk_i(clk), .prst_ni(rst_n),
    .ltssm_i(6'h10), .link_up_i(1'b1), .rate_i(3'd1),
    .rxstatus_i('0), .rxvalid_i('0), .dl_event_i(dl_event),
    .uclk_i(clk), .urst_ni(rst_n),
    .rd_addr_i(dbg_addr), .rd_req_i(dbg_req), .rd_data_o(dbg_data), .rd_valid_o(dbg_valid),
    .clr_i(dbg_clr)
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
                       input logic [31:0] base = 32'h1111_1111,
                       input bit be_set = 1'b0, input logic [3:0] fbe = 4'h0,
                       input logic [3:0] lbe = 4'h0,
                       input bit td = 1'b0);
    wb.delete();
    wb.push_back(is64 ? (wr ? RIVET_TLP_B0_MEMWR64 : RIVET_TLP_B0_MEMRD64)
                      : (wr ? RIVET_TLP_B0_MEMWR32 : RIVET_TLP_B0_MEMRD32));
    wb.push_back(8'h00);
    wb.push_back(td ? 8'h80 : 8'h00);   // TD: a TLP Digest follows (2.2.3)
    wb.push_back(8'(dw));
    wb.push_back(8'h01);
    wb.push_back(8'h00);
    wb.push_back(tag);
    wb.push_back(be_set ? {lbe, fbe} : ((dw > 1) ? 8'hFF : 8'h0F));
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
    if (td) begin
      wb.push_back(8'hEC); wb.push_back(8'hC0); wb.push_back(8'hDE); wb.push_back(8'h5A);
    end
    drive_wire();
  endtask

  // PG213 CQ descriptor DW2/DW3 of the read: requester ID at [31:16], tag at [39:32].
  int unsigned cq_beat;
  int unsigned cq_n;   // CQ packets
  logic [63:0] cq_desc1;
  always @(posedge clk) begin
    if (rst_n && cq_tvalid && cq_tready) begin
      if (cq_beat == 1) cq_desc1 <= cq_tdata;
      cq_beat <= cq_tlast ? 0 : cq_beat + 1;
      if (cq_tlast) cq_n <= cq_n + 1;
    end
  end

  logic [7:0] cpl[$];
  bit         cpl_done;
  int unsigned cpl_n;   // completions seen (tlast count)
  always @(posedge clk) begin
    if (rst_n && cc_dll_v && cc_dll_r) begin
      for (int b = 0; b < 8; b++)
        if (cc_dll_k[b]) cpl.push_back(cc_to_dll_d[8*b +: 8]);
      if (cc_dll_l) cpl_done <= 1'b1;
      if (cc_dll_l) cpl_n <= cpl_n + 1;
    end
  end

  int unsigned errs;
  // One-DW MemRd; d is the completion data.
  task automatic read1(input logic [31:0] addr, input logic [7:0] tag, output logic [31:0] d);
    repeat (8) @(posedge clk);
    cpl.delete();
    cpl_done = 1'b0;
    mem32(1'b0, 1, addr, tag);
    for (int c = 0; c < 2000 && !cpl_done; c++) @(posedge clk);
    d = (cpl.size() == 16) ? {cpl[15], cpl[14], cpl[13], cpl[12]} : 32'hxxxx_xxxx;
  endtask

  task automatic expect_rd(input string what, input logic [31:0] addr, input logic [7:0] tag,
                           input logic [31:0] exp);
    logic [31:0] d;
    read1(addr, tag, d);
    if (d !== exp) begin
      $display("ERROR: %s: MemRd 0x%08h returned 0x%08h, expected 0x%08h", what, addr, d, exp);
      errs++;
    end
  endtask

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
    cpl_n = 0;
    ur_n = 0; acc_n = 0; up_n = 0; ur_ack = 1'b0;
    sp_n = 0;
    poison_n = 0;
    pme_n = 0; pme_wait = 0; pme_ack = 1'b0;
    cq_n = 0;
    dl_event = '0;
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

    // --- Byte enables (PCIe Base 2.2.5, 2.2.9) ---
    // A write changes only its enabled bytes.
    mem32(1'b1, 1, 32'h0000_0060, 8'h40, 1'b0, 32'h1122_3344);
    mem32(1'b1, 1, 32'h0000_0060, 8'h41, 1'b0, 32'hAABB_CCDD, 1'b1, 4'b0110, 4'b0000);
    expect_rd("MemWr with First DW BE 0110", 32'h0000_0060, 8'h42, 32'h11BB_CC44);
    mem32(1'b1, 2, 32'h0000_0070, 8'h43, 1'b0, 32'h1111_1111);
    mem32(1'b1, 2, 32'h0000_0070, 8'h44, 1'b0, 32'h0505_0505, 1'b1, 4'b1000, 4'b0001);
    expect_rd("2-DW MemWr, First DW BE 1000: DW0", 32'h0000_0070, 8'h45, 32'h0511_1111);
    expect_rd("2-DW MemWr, Last DW BE 0001: DW1", 32'h0000_0074, 8'h46, 32'h2222_220A);
    // A read's completion gives Byte Count and Lower Address from its
    // byte enables.
    begin
      automatic logic [7:0]  rtag [4] = '{8'h47, 8'h48, 8'h49, 8'h4A};
      automatic int unsigned rlen [4] = '{1, 1, 2, 3};
      automatic logic [3:0]  rfbe [4] = '{4'b1100, 4'b0000, 4'b1110, 4'b1000};
      automatic logic [3:0]  rlbe [4] = '{4'b0000, 4'b0000, 4'b0011, 4'b0001};
      automatic int unsigned ebc  [4] = '{2, 1, 5, 6};
      automatic logic [6:0]  ela  [4] = '{7'h62, 7'h60, 7'h61, 7'h63};
      for (int i = 0; i < 4; i++) begin
        repeat (8) @(posedge clk);
        cpl.delete();
        cpl_done = 1'b0;
        mem32(1'b0, rlen[i], 32'h0000_0060, rtag[i], 1'b0, 32'h0, 1'b1, rfbe[i], rlbe[i]);
        for (int c = 0; c < 2000 && !cpl_done; c++) @(posedge clk);
        if (cpl.size() != 12 + 4 * rlen[i]) begin
          $display("ERROR: MemRd %0d DW BE %b/%b: completion %0d bytes, expected %0d",
                   rlen[i], rfbe[i], rlbe[i], cpl.size(), 12 + 4 * rlen[i]);
          errs++;
        end else if (({cpl[6][3:0], cpl[7]} != 12'(ebc[i])) || (cpl[11][6:0] != ela[i])) begin
          $display("ERROR: MemRd %0d DW BE %b/%b: Byte Count %0d, Lower Address %02h; expected %0d, %02h",
                   rlen[i], rfbe[i], rlbe[i], {cpl[6][3:0], cpl[7]}, cpl[11][6:0], ebc[i], ela[i]);
          errs++;
        end
      end
    end

    // --- A Completion carries its request's TC and Attr (2.2.9) ---
    // MemRd, TC 5, Attr {IDO, RO, NS} = 3'b111.
    repeat (8) @(posedge clk);
    cpl.delete();
    cpl_done = 1'b0;
    wb = '{RIVET_TLP_B0_MEMRD32, 8'h54, 8'h30, 8'h01, 8'h01, 8'h00, 8'h5C, 8'h0F,
           8'h00, 8'h00, 8'h00, 8'h60};
    drive_wire();
    for (int c = 0; c < 2000 && !cpl_done; c++) @(posedge clk);
    if (cpl.size() < 12) begin
      $display("ERROR: no completion to the read with TC 5");
      errs++;
    end else begin
      expect8("Cpl byte 1 (TC, Attr[2])", cpl[1], 8'h54);
      expect8("Cpl byte 2 (Attr[1:0])", cpl[2] & 8'h30, 8'h30);
    end

    // --- Flow control class of every request type (2.6.1) ---
    begin
      automatic logic [7:0]      fb0 [10] = '{8'h00, 8'h40, 8'h01, 8'h45, 8'h05, 8'h34,
                                             8'h74, 8'h0B, 8'h4C, 8'h4A};
      automatic rivet_fc_cls_e   fcl [10] = '{RIVET_FC_CLS_NP, RIVET_FC_CLS_P, RIVET_FC_CLS_NP,
                                             RIVET_FC_CLS_NP, RIVET_FC_CLS_NP, RIVET_FC_CLS_P,
                                             RIVET_FC_CLS_P, RIVET_FC_CLS_CPL, RIVET_FC_CLS_NP,
                                             RIVET_FC_CLS_CPL};
      for (int i = 0; i < 10; i++)
        if (rivet_tlp_fc_class(fb0[i]) != fcl[i]) begin
          $display("ERROR: flow control class of b0 %02h is %s, expected %s",
                   fb0[i], rivet_tlp_fc_class(fb0[i]).name(), fcl[i].name());
          errs++;
        end
    end

    // --- Unsupported Requests and drops (PCIe Base 2.3.1) ---
    // Each must give its credits back (one rx_accept_o) and leave CQ alone;
    // a non-posted one asks for one UR completion.
    begin
      // 4: a locked read inside BAR0 still gets UR. 5: FetchAdd32 (an
      // AtomicOp, non-posted). 6: Msg routed local, 4-DW header (posted).
      // 7: CplLk nobody asked for (dropped). 8: Vendor_Defined Type 0 (a
      // posted UR). 9: Vendor_Defined Type 1 (dropped silently).
      automatic int unsigned acc0, ur0, cq0, up0;
      automatic logic [7:0]  urb0 [10] = '{RIVET_TLP_B0_MEMRD32, RIVET_TLP_B0_MEMWR32,
                                           RIVET_TLP_B0_IORD,    RIVET_TLP_B0_IOWR,
                                           RIVET_TLP_B0_MRDLK32, 8'h4C, 8'h34, 8'h0B,
                                           8'h34, 8'h34};
      automatic logic [7:0]  urb7 [10] = '{8'h0C, 8'h0F, 8'h0F, 8'h0F, 8'h0F,
                                           8'h0F, 8'h0F, 8'h0F, 8'h7E, 8'h7F};
      automatic bit          lkexp [10] = '{1'b0, 1'b0, 1'b0, 1'b0, 1'b1,
                                           1'b0, 1'b0, 1'b0, 1'b0, 1'b0};
      automatic logic [31:0] uradr [10] = '{32'h1000_0064, 32'h1000_0000,
                                           32'h0000_0100, 32'h0000_0104,
                                           32'h0000_0060, 32'h0000_0060,
                                           32'h0000_0000, 32'h0000_0000,
                                           32'h0000_0000, 32'h0000_0000};
      automatic bit          urexp [10] = '{1'b1, 1'b0, 1'b1, 1'b1, 1'b1, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0};
      automatic bit          upexp [10] = '{1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0};
      // MemRd 1 DW, First DW BE 1100 at 0x...64: Byte Count 2, Lower Address 0x66.
      automatic logic [43:0] urf   [10] = '{{16'h0100, 8'h50, 12'd2, 8'h66},
                                           44'h0,
                                           {16'h0100, 8'h52, 12'd4, 8'h00},
                                           {16'h0100, 8'h53, 12'd4, 8'h00},
                                           {16'h0100, 8'h54, 12'd4, 8'h60},
                                           {16'h0100, 8'h55, 12'd4, 8'h00},
                                           44'h0, 44'h0, 44'h0, 44'h0};
      for (int i = 0; i < 10; i++) begin
        repeat (8) @(posedge clk);
        acc0 = acc_n; ur0 = ur_n; cq0 = cq_n; up0 = up_n;
        wb.delete();
        wb.push_back(urb0[i]);
        wb.push_back(8'h00); wb.push_back(8'h00); wb.push_back(8'h01);
        wb.push_back(8'h01); wb.push_back(8'h00);
        wb.push_back(8'h50 + 8'(i));
        wb.push_back(urb7[i]);
        for (int b = 3; b >= 0; b--) wb.push_back(uradr[i][8*b +: 8]);
        if ((urb0[i] == RIVET_TLP_B0_MEMWR32) || (urb0[i] == RIVET_TLP_B0_IOWR) ||
            (urb0[i] == 8'h4C) || (urb0[i] == 8'h34))
          repeat (4) wb.push_back(8'hA5);
        drive_wire();
        repeat (40) @(posedge clk);
        if (acc_n != acc0 + 1) begin
          $display("ERROR: dropped request %0d (b0 %02h): %0d credit returns, expected 1", i, urb0[i], acc_n - acc0);
          errs++;
        end
        if (up_n != up0 + (upexp[i] ? 1 : 0)) begin
          $display("ERROR: request %0d (b0 %02h): %0d posted-UR pulses, expected %0d", i, urb0[i], up_n - up0, upexp[i]);
          errs++;
        end
        if (cq_n != cq0) begin
          $display("ERROR: dropped request %0d (b0 %02h) reached CQ", i, urb0[i]);
          errs++;
        end
        if (ur_n != ur0 + (urexp[i] ? 1 : 0)) begin
          $display("ERROR: request %0d (b0 %02h): %0d UR requests, expected %0d", i, urb0[i], ur_n - ur0, urexp[i]);
          errs++;
        end else if (urexp[i] && (ur_lock_last != lkexp[i])) begin
          $display("ERROR: request %0d (b0 %02h): UR lock flag %0d, expected %0d", i, urb0[i], ur_lock_last, lkexp[i]);
          errs++;
        end else if (urexp[i] && (ur_last != urf[i])) begin
          $display("ERROR: request %0d (b0 %02h): UR {id, tag, byte count, lower address} %011h, expected %011h",
                   i, urb0[i], ur_last, urf[i]);
          errs++;
        end
      end
      // Set_Slot_Power_Limit (MsgD, routed local, code 0x50): value 0x5A,
      // scale 2 captured; dropped with its credits; no UR.
      repeat (8) @(posedge clk);
      acc0 = acc_n; ur0 = ur_n; up0 = up_n;
      wb = '{8'h74, 8'h00, 8'h00, 8'h01, 8'h01, 8'h00, 8'h00, 8'h50,
             8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00,
             8'h5A, 8'h02, 8'h00, 8'h00};
      drive_wire();
      repeat (40) @(posedge clk);
      if ((sp_n != 1) || (sp_last != 10'h25A) || (acc_n != acc0 + 1) || (ur_n != ur0) || (up_n != up0)) begin
        $display("ERROR: Set_Slot_Power_Limit: %0d captures, last %03h (expected 1, 25A), %0d credit returns, %0d URs",
                 sp_n, sp_last, acc_n - acc0, (ur_n - ur0) + (up_n - up0));
        errs++;
      end
      // A poisoned MemWr (EP, header byte 2 bit 6) is reported once (2.7.2),
      // its credits returned, no UR.
      repeat (8) @(posedge clk);
      acc0 = acc_n; ur0 = ur_n; up0 = up_n;
      wb = '{RIVET_TLP_B0_MEMWR32, 8'h00, 8'h40, 8'h01, 8'h01, 8'h00, 8'h5D, 8'h0F,
             8'h00, 8'h00, 8'h00, 8'h70, 8'h11, 8'h22, 8'h33, 8'h44};
      drive_wire();
      repeat (40) @(posedge clk);
      if ((poison_n != 1) || (acc_n != acc0 + 1) || (ur_n != ur0) || (up_n != up0)) begin
        $display("ERROR: poisoned MemWr: %0d poison reports (expected 1), %0d credit returns, %0d URs",
                 poison_n, acc_n - acc0, (ur_n - ur0) + (up_n - up0));
        errs++;
      end
      // PME_Turn_Off (Msg, broadcast from the RC, code 0x19): one PME_TO_Ack
      // request, held until taken; credits returned, no UR.
      repeat (8) @(posedge clk);
      acc0 = acc_n; ur0 = ur_n; up0 = up_n;
      wb = '{8'h33, 8'h00, 8'h00, 8'h00, 8'h01, 8'h00, 8'h00, 8'h19,
             8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00};
      drive_wire();
      repeat (40) @(posedge clk);
      if ((pme_n != 1) || pme_req || (acc_n != acc0 + 1) || (ur_n != ur0) || (up_n != up0)) begin
        $display("ERROR: PME_Turn_Off: %0d PME_TO_Ack requests taken (expected 1), request %0b, %0d credit returns, %0d URs",
                 pme_n, pme_req, acc_n - acc0, (ur_n - ur0) + (up_n - up0));
        errs++;
      end
      expect_rd("BAR0 read after the URs", 32'h0000_0060, 8'h58, 32'h11BB_CC44);
    end

    // A write over Max_Payload_Size (128 bytes here) is Malformed: dropped,
    // reported once, its credits returned, no UR (2.2.2, 2.3).
    begin
      automatic int unsigned a0, u0, p0;
      mem32(1'b1, 1, 32'h0000_0100, 8'h40, 1'b0, 32'h0BAD_0001);
      repeat (20) @(posedge clk);
      a0 = acc_n; u0 = ur_n; p0 = up_n;
      mem32(1'b1, 33, 32'h0000_0100, 8'h41, 1'b0, 32'h7777_0001);
      repeat (40) @(posedge clk);
      if ((malf_n != 1) || (acc_n != a0 + 1) || (ur_n != u0) || (up_n != p0)) begin
        $display("ERROR: 33-DW MemWr over MPS 128: %0d Malformed reports (expected 1), %0d credit returns, %0d URs",
                 malf_n, acc_n - a0, (ur_n - u0) + (up_n - p0));
        errs++;
      end
      expect_rd("BAR0 after a Malformed write", 32'h0000_0100, 8'h42, 32'h0BAD_0001);
    end

    // TD set: the TLP Digest after the payload is ignored, not checked (2.2.3,
    // 2.7.1). With a 3-DW header and an odd Length it fills a beat of its own,
    // which must not be parsed as the next TLP. Likewise a 4-DW-header read.
    begin
      automatic int unsigned a0, u0, p0, m0;
      repeat (20) @(posedge clk);
      a0 = acc_n; u0 = ur_n; p0 = up_n; m0 = malf_n;
      mem32(1'b1, 1, 32'h0000_0200, 8'h50, 1'b0, 32'hD16E_0001, 1'b0, 4'h0, 4'h0, 1'b1);
      mem32(1'b1, 3, 32'h0000_0210, 8'h51, 1'b0, 32'hD16E_0100, 1'b0, 4'h0, 4'h0, 1'b1);
      repeat (40) @(posedge clk);
      if ((malf_n != m0) || (acc_n != a0 + 2) || (ur_n != u0) || (up_n != p0)) begin
        $display("ERROR: MemWr with a digest: %0d Malformed reports, %0d credit returns (expected 2), %0d URs",
                 malf_n - m0, acc_n - a0, (ur_n - u0) + (up_n - p0));
        errs++;
      end
      expect_rd("1-DW MemWr with a digest", 32'h0000_0200, 8'h52, 32'hD16E_0001);
      expect_rd("3-DW MemWr with a digest: DW2", 32'h0000_0218, 8'h53, 32'h744A_0300);
      cpl.delete();
      cpl_done = 1'b0;
      mem32(1'b0, 1, 32'h0000_0200, 8'h54, 1'b1, 32'h0, 1'b0, 4'h0, 4'h0, 1'b1);
      for (int c = 0; c < 2000 && !cpl_done; c++) @(posedge clk);
      if ((cpl.size() != 16) || ({cpl[15], cpl[14], cpl[13], cpl[12]} !== 32'hD16E_0001)) begin
        $display("ERROR: MemRd64 with a digest: %0d completion bytes", cpl.size());
        errs++;
      end
      expect_rd("BAR0 after the digest TLPs", 32'h0000_0200, 8'h55, 32'hD16E_0001);
      if ((malf_n != m0) || (ur_n != u0) || (up_n != p0)) begin
        $display("ERROR: after the digest TLPs: %0d Malformed reports, %0d URs", malf_n - m0, (ur_n - u0) + (up_n - p0));
        errs++;
      end
    end

    // Messages reach the user interface, but only a Memory Read is completed
    // and only a Memory Write writes: a Msg gets no Completion, and a MsgD
    // whose bytes 8-11 name BAR0 RAM leaves it as it was (2.2.8).
    begin
      automatic int unsigned c0;
      repeat (20) @(posedge clk);
      c0 = cpl_n;
      wb.delete();
      wb = '{8'h30, 8'h00, 8'h00, 8'h00, 8'h01, 8'h00, 8'h60, 8'h31,
             8'h00, 8'h00, 8'h02, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00};
      drive_wire();
      wb.delete();
      wb = '{8'h70, 8'h00, 8'h00, 8'h01, 8'h01, 8'h00, 8'h61, 8'h7F,
             8'h00, 8'h00, 8'h02, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00,
             8'hEE, 8'hEE, 8'hEE, 8'hEE};
      drive_wire();
      repeat (200) @(posedge clk);
      if (cpl_n != c0) begin
        $display("ERROR: %0d Completion(s) for two Messages, expected none", cpl_n - c0);
        errs++;
      end
      expect_rd("BAR0 after a MsgD naming it", 32'h0000_0200, 8'h56, 32'hD16E_0001);
    end

    // An undefined Fmt/Type, and a Message other than Vendor_Defined on a TC
    // other than 0, is Malformed: dropped, reported, its credits returned, no
    // UR and no Completion (2.2.1, 2.2.8, 2.3). An AtomicOp is defined but not
    // supported: still UR (2.3.1).
    begin
      automatic int unsigned a0, u0, p0, m0, c0, q0;
      automatic logic [7:0] bad [4][$] = '{
        '{8'h43, 8'h00, 8'h00, 8'h01, 8'h01, 8'h00, 8'h62, 8'h0F,
          8'h00, 8'h00, 8'h02, 8'h40, 8'h11, 8'h22, 8'h33, 8'h44},
        '{8'h1B, 8'h00, 8'h00, 8'h01, 8'h01, 8'h00, 8'h63, 8'h0F,
          8'h00, 8'h00, 8'h02, 8'h40},
        '{8'h34, 8'h10, 8'h00, 8'h00, 8'h01, 8'h00, 8'h64, 8'h19,
          8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00},
        '{8'h30, 8'h30, 8'h00, 8'h00, 8'h01, 8'h00, 8'h65, 8'h31,
          8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00}};
      repeat (20) @(posedge clk);
      a0 = acc_n; u0 = ur_n; p0 = up_n; m0 = malf_n; c0 = cpl_n; q0 = pme_n;
      for (int i = 0; i < 4; i++) begin
        wb.delete();
        foreach (bad[i][b]) wb.push_back(bad[i][b]);
        drive_wire();
        repeat (60) @(posedge clk);
      end
      if ((malf_n != m0 + 4) || (acc_n != a0 + 4) || (ur_n != u0) || (up_n != p0) ||
          (cpl_n != c0) || (pme_n != q0)) begin
        $display("ERROR: undefined Fmt/Type and Messages off TC0: %0d Malformed (expected 4), %0d credit returns (4), %0d URs, %0d Completions, %0d PME_TO_Acks",
                 malf_n - m0, acc_n - a0, (ur_n - u0) + (up_n - p0), cpl_n - c0, pme_n - q0);
        errs++;
      end
      u0 = ur_n; m0 = malf_n;
      wb.delete();
      wb = '{8'h4C, 8'h00, 8'h00, 8'h01, 8'h01, 8'h00, 8'h66, 8'h0F,
             8'h00, 8'h00, 8'h02, 8'h40, 8'h00, 8'h00, 8'h00, 8'h01};
      drive_wire();
      for (int c = 0; c < 400 && (ur_n == u0); c++) @(posedge clk);
      if ((ur_n != u0 + 1) || (malf_n != m0)) begin
        $display("ERROR: FetchAdd AtomicOp: %0d URs (expected 1), %0d Malformed (0)", ur_n - u0, malf_n - m0);
        errs++;
      end
    end

    // Debug page (DBG_EN=1).
    expect_rd("debug ID", 32'h0000_8000, 8'h30, 32'h5249_5654);
    mem32(1'b1, 1, 32'h0000_0000, 8'h31, 1'b0, 32'hCAFE_0001);
    mem32(1'b1, 1, 32'h0000_8000, 8'h32, 1'b0, 32'hFFFF_FFFF);
    expect_rd("RAM below the debug page", 32'h0000_0000, 8'h33, 32'hCAFE_0001);
    repeat (3) begin
      @(posedge clk); dl_event[0] <= 1'b1;
      @(posedge clk); dl_event[0] <= 1'b0;
    end
    expect_rd("CNT_LCRC_ERR", 32'h0000_8020, 8'h34, 32'd3);
    mem32(1'b1, 1, 32'h0000_803C, 8'h35, 1'b0, 32'h0000_0001);
    repeat (20) @(posedge clk);
    expect_rd("CNT_LCRC_ERR after CLEAR", 32'h0000_8020, 8'h36, 32'd0);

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

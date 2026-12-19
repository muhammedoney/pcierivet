// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Fabric CfgRd0/CfgWr0 + cfg_mgmt against rivet_tl_cfg_space.

`timescale 1ns/1ps

module rivet_tl_cfg_tb;
  import rivet_pkg::*;

  logic clk, rst_n;
  logic [63:0] rx_d, tx_d;
  logic [15:0] own_id;
  logic        ext_synch;
  logic        soft_rst;
  logic        ur_event;
  logic        poison_event;
  logic        pme_req = 1'b0;
  logic        pme_ack;
  int unsigned pme_acks = 0;
  always @(posedge clk) if (pme_ack) pme_acks++;
  logic [2:0]  err_pend = 3'b000, err_ack;
  logic [4:0]  err_en;
  logic        d3hot;
  logic        sp_v = 1'b0;
  logic [7:0]  rx_k, tx_k;
  logic        rx_l, rx_v, rx_r;
  logic        tx_l, tx_v, tx_r;
  logic        rx_acc, tx_acc;
  logic [7:0]  rx_h0, tx_h0;
  logic [9:0]  rx_ln, tx_ln;

  logic        fab_req, fab_write, fab_ack, fab_busy;
  logic [9:0]  fab_addr;
  logic [3:0]  fab_be;
  logic [31:0] fab_wdata, fab_rdata;

  logic [9:0]  mgmt_addr;
  logic [7:0]  mgmt_fn;
  logic        mgmt_wr, mgmt_rd, mgmt_done;
  logic [31:0] mgmt_wdata, mgmt_rdata;
  logic [3:0]  mgmt_be;

  logic [31:0] bar0_base, bar0_mask;
  logic        bar0_mem_en, bus_master_en;

  rivet_tl_cfg_space u_space (
    .clk_i(clk), .rst_ni(rst_n), .soft_rst_i(soft_rst),
    .fab_req_i(fab_req), .fab_write_i(fab_write),
    .fab_addr_i(fab_addr), .fab_be_i(fab_be), .fab_wdata_i(fab_wdata),
    .fab_rdata_o(fab_rdata), .fab_ack_o(fab_ack), .fab_busy_o(fab_busy),
    .cfg_mgmt_addr_i(mgmt_addr), .cfg_mgmt_function_number_i(mgmt_fn),
    .cfg_mgmt_write_i(mgmt_wr), .cfg_mgmt_write_data_i(mgmt_wdata),
    .cfg_mgmt_byte_enable_i(mgmt_be), .cfg_mgmt_read_i(mgmt_rd),
    .cfg_mgmt_read_data_o(mgmt_rdata), .cfg_mgmt_read_write_done_o(mgmt_done),
    .cfg_mgmt_debug_access_i(1'b0),
    .bar0_base_o(bar0_base), .bar0_mask_o(bar0_mask), .bar0_mem_en_o(bar0_mem_en),
    .bus_master_en_o(bus_master_en),
    .max_payload_o(),
    .ext_synch_o(ext_synch),
    .err_en_o(err_en),
    .d3hot_o(d3hot),
    .primary_bus_o(), .msi_enable_o(), .msi_addr_o(), .msi_data_o(),
    .aer_set_cor_i(1'b0), .aer_set_nonfatal_i(1'b0), .ur_detected_i(ur_event), .poison_detected_i(poison_event),
    .slot_pwr_valid_i(sp_v), .slot_pwr_value_i(8'hA5), .slot_pwr_scale_i(2'd1),
    .link_up_i(1'b1), .link_speed_i(4'h1), .link_width_i(6'h4)
  );

  rivet_tl_cfg u_dut (
    .clk_i(clk), .rst_ni(rst_n), .own_id_o(own_id), .soft_rst_i(soft_rst),
    .rx_tdata_i(rx_d), .rx_tkeep_i(rx_k), .rx_tlast_i(rx_l),
    .rx_tvalid_i(rx_v), .rx_tready_o(rx_r),
    .tx_tdata_o(tx_d), .tx_tkeep_o(tx_k), .tx_tlast_o(tx_l),
    .tx_tvalid_o(tx_v), .tx_tready_i(tx_r),
    .fab_req_o(fab_req), .fab_write_o(fab_write),
    .fab_addr_o(fab_addr), .fab_be_o(fab_be), .fab_wdata_o(fab_wdata),
    .fab_rdata_i(fab_rdata), .fab_ack_i(fab_ack), .fab_busy_i(fab_busy),
    .ur_ack_o(), .pme_to_req_i(pme_req), .pme_to_ack_o(pme_ack), .err_msg_pend_i(err_pend), .err_msg_ack_o(err_ack), .ur_event_o(ur_event), .poison_event_o(poison_event),
    .rx_accept_o(rx_acc), .rx_hdr0_o(rx_h0), .rx_len_dw_o(rx_ln),
    .tx_accept_o(tx_acc), .tx_hdr0_o(tx_h0), .tx_len_dw_o(tx_ln)
  );

  initial clk = 1'b0;
  always #4 clk = ~clk;

  logic [63:0] beat0, beat1;
  logic [15:0] cpl0_id;

  task automatic drive_two(input logic [63:0] a, input logic [63:0] b,
                           input logic [7:0] kb);
    @(posedge clk);
    rx_d = a; rx_k = 8'hFF; rx_l = 1'b0; rx_v = 1'b1;
    @(posedge clk);
    rx_d = b; rx_k = kb; rx_l = 1'b1;
    @(posedge clk);
    rx_v = 1'b0; rx_l = 1'b0;
  endtask

  task automatic mgmt_read(input logic [9:0] a, output logic [31:0] d);
    @(posedge clk);
    mgmt_addr = a; mgmt_fn = 8'h00; mgmt_be = 4'hF;
    mgmt_rd = 1'b1; mgmt_wr = 1'b0;
    @(posedge clk);
    mgmt_rd = 1'b0;
    wait (mgmt_done);
    d = mgmt_rdata;
    @(posedge clk);
  endtask

  task automatic mgmt_write(input logic [9:0] a, input logic [31:0] d,
                            input logic [3:0] be);
    @(posedge clk);
    mgmt_addr = a; mgmt_fn = 8'h00; mgmt_be = be; mgmt_wdata = d;
    mgmt_wr = 1'b1; mgmt_rd = 1'b0;
    @(posedge clk);
    mgmt_wr = 1'b0;
    wait (mgmt_done);
    @(posedge clk);
  endtask

  initial begin
    rst_n = 1'b0; soft_rst = 1'b0;
    rx_v = 1'b0; rx_l = 1'b0; rx_d = '0; rx_k = '0; tx_r = 1'b1;
    mgmt_addr = '0; mgmt_fn = '0; mgmt_wr = 1'b0; mgmt_rd = 1'b0;
    mgmt_wdata = '0; mgmt_be = '0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // --- cfg_mgmt: Vendor/Device ---
    begin
      automatic logic [31:0] d;
      mgmt_read(10'd0, d);
      if (d[15:0] !== RIVET_CFG_VENDOR_ID || d[31:16] !== RIVET_CFG_DEVICE_ID) begin
        $error("mgmt vendor %08h", d);
        $fatal(1);
      end
    end

    // Enable Memory Space via cfg_mgmt
    mgmt_write(10'd1, 32'h0000_0002, 4'h1);

    // BAR0 size probe
    mgmt_write(10'd4, 32'hFFFF_FFFF, 4'hF);
    begin
      automatic logic [31:0] d;
      mgmt_read(10'd4, d);
      if (d !== RIVET_CFG_BAR0_MASK) begin
        $error("BAR0 mask mgmt %08h", d);
        $fatal(1);
      end
    end
    // Program BAR0 base 0
    mgmt_write(10'd4, 32'h0000_0000, 4'hF);

    // Cap pointer
    begin
      automatic logic [31:0] d;
      mgmt_read(10'd13, d);
      if (d[7:0] !== RIVET_CFG_CAP_PTR) begin
        $error("cap ptr %02h", d[7:0]);
        $fatal(1);
      end
      mgmt_read(10'd16, d); // PM
      if (d[7:0] !== 8'h01) begin $error("PM id"); $fatal(1); end
      mgmt_read(10'd20, d); // MSI
      if (d[7:0] !== 8'h05) begin $error("MSI id"); $fatal(1); end
      mgmt_read(10'd28, d); // PCIe
      if (d[7:0] !== 8'h10) begin $error("PCIe id"); $fatal(1); end
    end

    // --- Fabric CfgRd0 Vendor ---
    beat0 = {8'h0F, 8'h11, 8'h00, 8'h01, 8'h00, 8'h01, 8'h00, RIVET_TLP_B0_CFGRD0};
    beat1 = {32'h0, 8'h00, 8'h00, 8'h00, 8'h00};
    drive_two(beat0, beat1, 8'h0F);

    wait (tx_v);
    if (tx_d[7:0] !== RIVET_TLP_B0_CPLD) begin
      $error("beat0 not CplD %02h", tx_d[7:0]);
      $fatal(1);
    end
    // No Type 0 CfgWr yet: Completer ID is bus 0, device 0, function 0.
    if (tx_d[47:32] !== 16'h0000) begin
      $display("ERROR: completer ID before capture %02h%02h, expected 0000", tx_d[39:32], tx_d[47:40]);
      $fatal(1);
    end
    @(posedge clk);
    wait (tx_v && tx_l);
    if (tx_d[47:32] !== RIVET_CFG_VENDOR_ID) begin
      $error("vendor mismatch %04h", tx_d[47:32]);
      $fatal(1);
    end
    if (tx_d[63:48] !== RIVET_CFG_DEVICE_ID) begin
      $error("device mismatch %04h", tx_d[63:48]);
      $fatal(1);
    end
    @(posedge clk);

    // Fabric CfgWr0 BAR0 FFFFFFFF → mask
    beat0 = {8'h0F, 8'h11, 8'h00, 8'h01, 8'h00, 8'h01, 8'h00, RIVET_TLP_B0_CFGWR0};
    // Bus 0x5A, device 5, function 0: the function captures bus and device.
    beat1 = {32'hFFFF_FFFF, 8'h10, 8'h00, 8'h28, 8'h5A};
    drive_two(beat0, beat1, 8'hFF);
    wait (tx_v);
    if (tx_d[7:0] !== RIVET_TLP_B0_CPL) begin
      $error("expected Cpl %02h", tx_d[7:0]);
      $fatal(1);
    end
    @(posedge clk);
    wait (tx_v && tx_l);
    @(posedge clk);

    beat0 = {8'h0F, 8'h11, 8'h00, 8'h01, 8'h00, 8'h01, 8'h00, RIVET_TLP_B0_CFGRD0};
    beat1 = {32'h0, 8'h10, 8'h00, 8'h00, 8'h00};
    drive_two(beat0, beat1, 8'h0F);
    wait (tx_v);
    cpl0_id = {tx_d[39:32], tx_d[47:40]};
    @(posedge clk);
    wait (tx_v && tx_l);
    if (own_id !== 16'h5A28) begin
      $display("ERROR: own_id_o %04h, expected 5A28", own_id);
      $fatal(1);
    end
    if (cpl0_id !== 16'h5A28) begin
      $display("ERROR: completer ID after capture %04h, expected 5A28", cpl0_id);
      $fatal(1);
    end
    if (tx_d[63:32] !== RIVET_CFG_BAR0_MASK) begin
      $error("BAR0 mask got %08h", tx_d[63:32]);
      $fatal(1);
    end

    if (!bar0_mem_en) begin
      $error("MSE not set");
      $fatal(1);
    end
    if (!bus_master_en) begin
      // BME may be off after reset; smoke only requires MSE path
    end

    // A CfgRd sent with TC 1 and Attr 101 (Relaxed Ordering, ID-Based
    // Ordering): its Completion copies TC and Attr from the request (2.2.9).
    begin
      beat0 = {8'h0F, 8'h13, 8'h00, 8'h01, 8'h00, 8'h10, 8'h14, RIVET_TLP_B0_CFGRD0};
      beat1 = {32'h0, 8'h00, 8'h00, 8'h00, 8'h00};
      repeat (20) @(posedge clk);
      wait (rx_r);
      drive_two(beat0, beat1, 8'h0F);
      wait (tx_v);
      if ((tx_d[14:12] !== 3'd1) || (tx_d[10] !== 1'b1) || (tx_d[21:20] !== 2'b01)) begin
        $display("ERROR: Completion of a TC 1, Attr 101 CfgRd: header DW0 %08h, TC %0d Attr %b%b",
                 tx_d[31:0], tx_d[14:12], tx_d[10], tx_d[21:20]);
        $fatal(1);
      end
      @(posedge clk);
      wait (tx_v && tx_l);
      @(posedge clk);
    end

    // --- Registers as a host finds them (PCIe Base 7.5.1.3, 7.8.4, 7.8.7, 7.8.19) ---
    begin
      automatic logic [31:0] d;
      // DW3: Cache Line Size read-write, Latency Timer hardwired 0.
      mgmt_write(10'd3, 32'h00FF_FF10, 4'hF);
      mgmt_read(10'd3, d);
      if (d[15:0] !== 16'h0010) begin
        $display("ERROR: DW3 %08h after writing 00FFFF10: Cache Line Size RW, Latency Timer 0 expected", d);
        $fatal(1);
      end
      // Device Control at reset: Relaxed Ordering and No Snoop enabled,
      // Max_Read_Request_Size 512 bytes (010b), Max_Payload_Size 128.
      mgmt_read(10'd30, d);
      if (d[15:0] !== 16'h2810) begin
        $display("ERROR: Device Control %04h at reset, expected 2810", d[15:0]);
        $fatal(1);
      end
      // Extended Tag Field and Phantom Functions are not supported: their
      // enables read 0.
      mgmt_write(10'd30, 32'h0000_2B10, 4'h3);
      mgmt_read(10'd30, d);
      if (d[9:8] !== 2'b00) begin
        $display("ERROR: Device Control %04h: Extended Tag / Phantom Functions Enable writable", d[15:0]);
        $fatal(1);
      end
      // Link Control of an Endpoint: Link Disable, Retrain Link and Enable
      // Clock PM (no Clock PM in Link Capabilities) read 0; CCC, ES RW.
      mgmt_write(10'd32, 32'h0000_01F0, 4'h3);
      mgmt_read(10'd32, d);
      if (d[15:0] !== 16'h00C0) begin
        $display("ERROR: Link Control %04h after writing 01F0, expected 00C0", d[15:0]);
        $fatal(1);
      end
      // Extended Synch (bit 7) goes to the LTSSM.
      if (ext_synch !== 1'b1) begin
        $display("ERROR: Extended Synch set in Link Control, ext_synch_o %b", ext_synch);
        $fatal(1);
      end
      mgmt_write(10'd32, 32'h0000_0040, 4'h3);
      if (ext_synch !== 1'b0) begin
        $display("ERROR: Extended Synch cleared in Link Control, ext_synch_o %b", ext_synch);
        $fatal(1);
      end
      // Link Control 2: Target Link Speed starts at the highest speed in Link
      // Capabilities, and is read-write.
      mgmt_read(10'd40, d);
      if (d[3:0] !== 4'(RIVET_CFG_LINK_SPEED_CAP)) begin
        $display("ERROR: Link Control 2 %04h at reset, Target Link Speed %0d expected", d[15:0],
                 RIVET_CFG_LINK_SPEED_CAP);
        $fatal(1);
      end
      mgmt_write(10'd40, 32'h0000_0001, 4'h1);
      mgmt_read(10'd40, d);
      if (d[3:0] !== 4'h1) begin
        $display("ERROR: Link Control 2 %04h: Target Link Speed not read-write", d[15:0]);
        $fatal(1);
      end
    end

    // --- Type 0 CfgRd to function 1 of this single-function device: UR (7.3.1) ---
    beat0 = {8'h0F, 8'h12, 8'h00, 8'h01, 8'h00, 8'h01, 8'h00, RIVET_TLP_B0_CFGRD0};
    beat1 = {32'h0, 8'h00, 8'h00, 8'h29, 8'h5A};
    drive_two(beat0, beat1, 8'h0F);
    wait (tx_v);
    if ((tx_d[7:0] !== RIVET_TLP_B0_CPL) || (tx_d[55:53] !== 3'b001)) begin
      $display("ERROR: CfgRd to function 1: completion %02h status %0d, expected Cpl with UR",
               tx_d[7:0], tx_d[55:53]);
      $fatal(1);
    end
    @(posedge clk);
    wait (tx_v && tx_l);
    @(posedge clk);
    if (own_id !== 16'h5A28) begin
      $display("ERROR: own_id_o %04h after a request to function 1, expected 5A28", own_id);
      $fatal(1);
    end
    // --- Type 1 CfgRd at an Endpoint: UR (no bus below it) ---
    beat0 = {8'h0F, 8'h13, 8'h00, 8'h01, 8'h00, 8'h01, 8'h00, RIVET_TLP_B0_CFGRD1};
    beat1 = {32'h0, 8'h00, 8'h00, 8'h00, 8'h5B};
    drive_two(beat0, beat1, 8'h0F);
    wait (tx_v);
    if ((tx_d[7:0] !== RIVET_TLP_B0_CPL) || (tx_d[55:53] !== 3'b001)) begin
      $display("ERROR: Type 1 CfgRd: completion %02h status %0d, expected Cpl with UR",
               tx_d[7:0], tx_d[55:53]);
      $fatal(1);
    end
    @(posedge clk);
    wait (tx_v && tx_l);
    @(posedge clk);

    // Set_Slot_Power_Limit captured into Device Capabilities [27:18] (7.8.3).
    begin
      automatic logic [31:0] d;
      @(posedge clk); sp_v = 1'b1; @(posedge clk); sp_v = 1'b0;
      mgmt_read(10'd29, d);
      if (d[27:18] !== 10'h1A5) begin
        $display("ERROR: Device Capabilities %08h: Captured Slot Power Limit %03h, expected 1A5", d, d[27:18]);
        $fatal(1);
      end
    end

    // The UR shows in Device Status as UR Detected. Its severity bit comes
    // from the controller (Advisory or not, 6.2.3.2.4), not from the UR input.
    begin
      automatic logic [31:0] d;
      mgmt_read(10'd30, d);
      if (d[19:16] !== 4'b1000) begin
        $display("ERROR: Device Status %04h after a UR, expected UR Detected alone", d[31:16]);
        $fatal(1);
      end
    end

    // --- A poisoned CfgWr is discarded with UR (2.7.2.2) and logged ---
    begin
      automatic logic [31:0] il, d;
      mgmt_write(10'd30, 32'h000F_0000, 4'hC);   // clear Device Status (RW1C)
      mgmt_read(10'd15, il);
      beat0 = {8'h0F, 8'h14, 8'h00, 8'h01, 8'h00, 8'h41, 8'h00, RIVET_TLP_B0_CFGWR0};  // byte 2: EP
      beat1 = {24'h0, ~il[7:0], 8'h3C, 8'h00, 8'h28, 8'h5A};
      drive_two(beat0, beat1, 8'hFF);
      wait (tx_v);
      if ((tx_d[7:0] !== RIVET_TLP_B0_CPL) || (tx_d[55:53] !== 3'b001)) begin
        $display("ERROR: poisoned CfgWr: completion %02h status %0d, expected Cpl with UR",
                 tx_d[7:0], tx_d[55:53]);
        $fatal(1);
      end
      @(posedge clk);
      wait (tx_v && tx_l);
      @(posedge clk);
      mgmt_read(10'd15, d);
      if (d[7:0] !== il[7:0]) begin
        $display("ERROR: a poisoned CfgWr changed Interrupt Line %02h -> %02h", il[7:0], d[7:0]);
        $fatal(1);
      end
      mgmt_read(10'd1, d);
      if (d[31] !== 1'b1) begin
        $display("ERROR: Status %04h after a poisoned request: Detected Parity Error 0", d[31:16]);
        $fatal(1);
      end
      mgmt_read(10'd30, d);
      // UR Detected here; Correctable (Advisory, a UR'd non-posted request) is
      // set by the controller, so neither severity bit comes from this block.
      if ((d[19:16] !== 4'b1000)) begin
        $display("ERROR: Device Status %04h after a poisoned request: UR Detected alone expected", d[31:16]);
        $fatal(1);
      end
    end

    // --- PME_TO_Ack: Msg, 4-DW header, routing 101, code 0x1B (5.3.3.2.1) ---
    begin
      @(posedge clk); pme_req = 1'b1;
      wait (tx_v);
      pme_req = 1'b0;
      if ((tx_d[7:0] !== 8'h35) || (tx_d[31:8] !== 24'h0) ||
          ({tx_d[39:32], tx_d[47:40]} !== own_id) || (tx_d[63:56] !== 8'h1B)) begin
        $display("ERROR: PME_TO_Ack header DW0-1 %016h, expected b0 35, length 0, Requester ID %04h, code 1B",
                 tx_d, own_id);
        $fatal(1);
      end
      @(posedge clk);
      wait (tx_v && tx_l);
      if ((tx_k !== 8'hFF) || (tx_d !== 64'h0)) begin
        $display("ERROR: PME_TO_Ack header DW2-3 %016h keep %02h, expected 0, FF", tx_d, tx_k);
        $fatal(1);
      end
      @(posedge clk);
      pme_req = 1'b0;
      if (pme_acks != 1) begin
        $display("ERROR: PME_TO_Ack: %0d acks, expected 1", pme_acks);
        $fatal(1);
      end
    end

    // Error Messages (6.2.5): ERR_FATAL goes before ERR_NONFATAL, each a 4-DW
    // Msg routed to the Root Complex with its code, and acked once.
    begin
      @(posedge clk); err_pend = 3'b110;
      wait (tx_v);
      if ((tx_d[7:0] !== 8'h30) || (tx_d[31:8] !== 24'h0) ||
          ({tx_d[39:32], tx_d[47:40]} !== own_id) || (tx_d[63:56] !== 8'h33)) begin
        $display("ERROR: first error Message header DW0-1 %016h, expected b0 30, code 33 (ERR_FATAL)", tx_d);
        $fatal(1);
      end
      err_pend = 3'b010;
      wait (tx_v && tx_l && tx_r);
      @(posedge clk); #1;
      wait (tx_v && !tx_l);
      if ((tx_d[7:0] !== 8'h30) || (tx_d[63:56] !== 8'h31)) begin
        $display("ERROR: second error Message header DW0-1 %016h, expected b0 30, code 31 (ERR_NONFATAL)", tx_d);
        $fatal(1);
      end
      err_pend = 3'b000;
      wait (tx_v && tx_l && tx_r);
      @(posedge clk); #1;
    end
    // Device Capabilities: Role-Based Error Reporting, MPS Supported 1024 B.
    // Device Control report enables reach the controller.
    begin
      automatic logic [31:0] d;
      mgmt_read(10'd29, d);
      if ((d[15] !== 1'b1) || (d[2:0] !== 3'b011)) begin
        $display("ERROR: Device Capabilities %08h: RBER (bit 15) 1 and MPS Supported 011 expected", d);
        $fatal(1);
      end
      mgmt_read(10'd30, d);
      mgmt_write(10'd30, {16'h0, d[15:4], 4'b1010}, 4'h3);
      if (err_en[3:0] !== 4'b1010) begin
        $display("ERROR: Device Control report enables 1010 written, err_en_o %05b", err_en);
        $fatal(1);
      end
      mgmt_write(10'd30, {16'h0, d[15:0]}, 4'h3);
    end

    // PMCSR PowerState: D3hot is taken, D1 and D2 (not supported) are not.
    // D3hot to D0 with No_Soft_Reset 0 is an internal reset: Command and
    // Device Control read their reset values again (PCI PM 1.2, 5.4.1).
    begin
      automatic logic [31:0] d;
      mgmt_write(10'd1, 32'h0000_0006, 4'hF);
      mgmt_write(10'd30, 32'h0000_2830, 4'h3);
      mgmt_write(10'd17, 32'h0000_0003, 4'h1);
      mgmt_read(10'd17, d);
      if (d[1:0] !== 2'b11) begin
        $display("ERROR: PowerState %0d after a D3hot write, expected 3", d[1:0]);
        $fatal(1);
      end
      if (d3hot !== 1'b1) begin
        $display("ERROR: d3hot_o %b in D3hot, expected 1 (the DLL takes the link to L1)", d3hot);
        $fatal(1);
      end
      if (d[3]) begin
        $display("ERROR: No_Soft_Reset set, the reset below is not tested");
        $fatal(1);
      end
      mgmt_write(10'd17, 32'h0000_0001, 4'h1);
      mgmt_read(10'd17, d);
      if (d[1:0] !== 2'b11) begin
        $display("ERROR: PowerState %0d after a D1 write, expected 3 (D1 not supported)", d[1:0]);
        $fatal(1);
      end
      if (d3hot !== 1'b1) begin
        $display("ERROR: d3hot_o %b after a refused D1 write, expected 1", d3hot);
        $fatal(1);
      end
      mgmt_write(10'd17, 32'h0000_0000, 4'h1);
      repeat (4) @(posedge clk);
      wait (!fab_busy);
      mgmt_read(10'd17, d);
      if (d[1:0] !== 2'b00) begin
        $display("ERROR: PowerState %0d after a D0 write, expected 0", d[1:0]);
        $fatal(1);
      end
      if (d3hot !== 1'b0) begin
        $display("ERROR: d3hot_o %b back in D0, expected 0", d3hot);
        $fatal(1);
      end
      mgmt_read(10'd1, d);
      if (d[2:1] !== 2'b00) begin
        $display("ERROR: Command %04h after D3hot to D0, expected MSE and BME clear", d[15:0]);
        $fatal(1);
      end
      mgmt_read(10'd30, d);
      if (d[15:0] !== 16'h2810) begin
        $display("ERROR: Device Control %04h after D3hot to D0, expected 2810", d[15:0]);
        $fatal(1);
      end
      // The link stayed up: no new Set_Slot_Power_Limit comes, so the
      // captured value is kept.
      mgmt_read(10'd29, d);
      if (d[27:18] !== 10'h1A5) begin
        $display("ERROR: Captured Slot Power Limit %03h after D3hot to D0, expected 1A5 kept", d[27:18]);
        $fatal(1);
      end
    end

    // Hot Reset / DL_Down: the captured ID goes back to 0000.
    @(posedge clk); soft_rst = 1'b1;
    @(posedge clk); soft_rst = 1'b0;
    @(posedge clk);
    if (own_id !== 16'h0000) begin
      $display("ERROR: own_id_o %04h after soft reset, expected 0000", own_id);
      $fatal(1);
    end
    // Configuration space is back at reset: MSE clear, BAR0 reads 0.
    // The re-init walks all 1024 DW; drive_two does not wait for ready.
    wait (!fab_busy);
    @(posedge clk);
    if (bar0_mem_en) begin
      $display("ERROR: MSE still set after soft reset");
      $fatal(1);
    end
    begin
      automatic logic [31:0] d;
      mgmt_read(10'd29, d);
      if (d[27:18] !== 10'h000) begin
        $display("ERROR: Captured Slot Power Limit %03h after soft reset, expected 000", d[27:18]);
        $fatal(1);
      end
    end
    beat0 = {8'h0F, 8'h11, 8'h00, 8'h01, 8'h00, 8'h01, 8'h00, RIVET_TLP_B0_CFGRD0};
    beat1 = {32'h0, 8'h10, 8'h00, 8'h00, 8'h00};
    drive_two(beat0, beat1, 8'h0F);
    wait (tx_v);
    @(posedge clk);
    wait (tx_v && tx_l);
    if (tx_d[63:32] !== 32'h0) begin
      $display("ERROR: BAR0 %08h after soft reset, expected 0", tx_d[63:32]);
      $fatal(1);
    end

    $display("PASS: rivet_tl_cfg_tb");
    $finish;
  end

  initial begin
    #50000;
    $error("timeout cfg tb");
    $fatal(1);
  end
endmodule : rivet_tl_cfg_tb

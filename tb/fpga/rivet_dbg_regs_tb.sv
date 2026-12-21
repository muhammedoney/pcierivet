// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// rivet_dbg_regs: identification, link state, LTSSM history, saturating
// counters, CLEAR, and reads that cross from the user clock while the
// counters change on every pclk.

`timescale 1ns/1ps

module rivet_dbg_regs_tb;
  localparam logic [31:0] BID   = 32'h1234_ABCD;
  localparam logic [31:0] BDATE = 32'h2026_1219;

  logic pclk = 1'b0, uclk = 1'b0;
  always #2.0 pclk = ~pclk;   // 250 MHz
  always #2.7 uclk = ~uclk;   // unrelated user clock

  logic        prst_n, urst_n;
  logic [5:0]  ltssm;
  logic        link_up;
  logic [2:0]  rate;
  logic [11:0] rxstatus;
  logic [3:0]  rxvalid;
  logic [4:0]  dl_event;
  logic [5:0]  rd_addr;
  logic        rd_req, rd_valid, clr;
  logic [31:0] rd_data;
  logic [31:0] cnt_rec;   // CNT_RECOVERY in pclk, for the ILA

  rivet_dbg_regs #(.BUILD_ID(BID), .BUILD_DATE(BDATE)) dut (
    .pclk_i(pclk), .prst_ni(prst_n),
    .ltssm_i(ltssm), .link_up_i(link_up), .rate_i(rate),
    .rxstatus_i(rxstatus), .rxvalid_i(rxvalid), .dl_event_i(dl_event),
    .uclk_i(uclk), .urst_ni(urst_n),
    .rd_addr_i(rd_addr), .rd_req_i(rd_req), .rd_data_o(rd_data), .rd_valid_o(rd_valid),
    .clr_i(clr), .cnt_recovery_o(cnt_rec)
  );

  int errors = 0;

  // DW index of each register in the page (byte offset 0x8000 + 4 * index).
  localparam int R_ID = 0, R_BID = 1, R_BDATE = 2, R_LINK = 3, R_H0 = 4, R_H1 = 5;
  localparam int R_REC = 6, R_RXERR = 7, R_LCRC = 8, R_NAKTX = 9, R_NAKRX = 10;
  localparam int R_REPLAY = 11, R_ROLL = 12, R_LDOWN = 13, R_CLEAR = 15;

  task automatic rd(input int a, output logic [31:0] d);
    @(posedge uclk);
    rd_addr <= 6'(a);
    rd_req  <= 1'b1;
    @(posedge uclk);
    rd_req  <= 1'b0;
    for (int c = 0; c < 200; c++) begin
      if (rd_valid) begin
        d = rd_data;
        return;
      end
      @(posedge uclk);
    end
    $display("ERROR: read of DW %0d got no rd_valid", a);
    errors++;
    d = 'x;
  endtask

  task automatic expect_rd(input string what, input int a, input logic [31:0] exp);
    logic [31:0] d;
    rd(a, d);
    if (d !== exp) begin
      $display("ERROR: %s reads 0x%08h, expected 0x%08h", what, d, exp);
      errors++;
    end
  endtask

  task automatic pclks(input int n);
    repeat (n) @(posedge pclk);
  endtask

  task automatic go_state(input logic [5:0] s);
    @(posedge pclk);
    ltssm <= s;
    pclks(3);
  endtask

  task automatic pulse_event(input int b);
    @(posedge pclk);
    dl_event[b] <= 1'b1;
    @(posedge pclk);
    dl_event[b] <= 1'b0;
  endtask

  task automatic rx_err_cycle(input int lane, input logic [2:0] st);
    @(posedge pclk);
    rxvalid[lane]            <= 1'b1;
    rxstatus[3*lane +: 3]    <= st;
    @(posedge pclk);
    rxvalid  <= '0;
    rxstatus <= '0;
  endtask

  task automatic do_clear();
    @(posedge uclk);
    clr <= 1'b1;
    @(posedge uclk);
    clr <= 1'b0;
    repeat (20) @(posedge uclk);
  endtask

  logic [31:0] d, prev;

  initial begin
    prst_n = 1'b0; urst_n = 1'b0;
    ltssm = 6'h00; link_up = 1'b0; rate = 3'd0;
    rxstatus = '0; rxvalid = '0; dl_event = '0;
    rd_addr = '0; rd_req = 1'b0; clr = 1'b0;
    pclks(10);
    prst_n = 1'b1; urst_n = 1'b1;
    pclks(10);

    expect_rd("ID", R_ID, 32'h5249_5654);
    expect_rd("BUILD_ID", R_BID, BID);
    expect_rd("BUILD_DATE", R_BDATE, BDATE);

    // Detect -> Polling -> Configuration -> L0 -> Recovery -> L0.
    go_state(6'h02);
    go_state(6'h05);
    go_state(6'h10);
    @(posedge pclk); link_up <= 1'b1; rate <= 3'd1;
    go_state(6'h0B);
    go_state(6'h10);
    expect_rd("LINK", R_LINK, {20'h0, 3'd1, 1'b1, 2'b00, 6'h10});
    expect_rd("LTSSM_HIST0", R_H0, 32'h0510_0B10);
    expect_rd("LTSSM_HIST1", R_H1, 32'h0000_0002);
    expect_rd("CNT_RECOVERY", R_REC, 32'd1);
    if (cnt_rec !== 32'd1) begin
      $display("ERROR: cnt_recovery_o is %0d, expected 1", cnt_rec);
      errors++;
    end

    // Each counter counts one per pulse.
    for (int b = 0; b < 5; b++) begin
      pulse_event(b);
      pulse_event(b);
    end
    expect_rd("CNT_LCRC_ERR", R_LCRC, 32'd2);
    expect_rd("CNT_NAK_TX", R_NAKTX, 32'd2);
    expect_rd("CNT_NAK_RX", R_NAKRX, 32'd2);
    expect_rd("CNT_REPLAY", R_REPLAY, 32'd2);
    expect_rd("CNT_REPLAY_ROLL", R_ROLL, 32'd2);
    // RxStatus 3'b100-3'b111 with rxvalid counts; 3'b001 (SKP added) and
    // an error code without rxvalid do not.
    rx_err_cycle(0, 3'b100);
    rx_err_cycle(3, 3'b111);
    rx_err_cycle(2, 3'b001);
    @(posedge pclk); rxstatus[5:3] <= 3'b101; @(posedge pclk); rxstatus <= '0;
    expect_rd("CNT_RXERR", R_RXERR, 32'd2);
    @(posedge pclk); link_up <= 1'b0;
    pclks(3);
    @(posedge pclk); link_up <= 1'b1;
    expect_rd("CNT_LINK_DOWN", R_LDOWN, 32'd1);

    // Saturation: 0xFFFF_FFFE plus three pulses is 0xFFFF_FFFF.
    @(posedge pclk);
    force dut.cnt_q[4] = 32'hFFFF_FFFE;   // CNT_NAK_RX (counter 4)
    @(posedge pclk);
    release dut.cnt_q[4];
    pulse_event(2);
    pulse_event(2);
    pulse_event(2);
    expect_rd("CNT_NAK_RX after saturating", R_NAKRX, 32'hFFFF_FFFF);

    // CLEAR zeroes counters and history.
    do_clear();
    for (int a = R_REC; a <= R_LDOWN; a++) expect_rd($sformatf("counter DW %0d after CLEAR", a), a, 32'd0);
    expect_rd("LTSSM_HIST0 after CLEAR", R_H0, {24'h0, 2'b00, 6'h10});
    expect_rd("LTSSM_HIST1 after CLEAR", R_H1, 32'd0);
    if (cnt_rec !== 32'd0) begin
      $display("ERROR: cnt_recovery_o is %0d after CLEAR, expected 0", cnt_rec);
      errors++;
    end

    // Reads back to back while CNT_REPLAY counts on every pclk: never a
    // lower value than the previous read, and always moving forward.
    fork
      begin
        @(posedge pclk);
        dl_event[3] <= 1'b1;
        repeat (3000) @(posedge pclk);
        dl_event[3] <= 1'b0;
      end
      begin
        prev = 0;
        pclks(5);
        for (int i = 0; i < 200; i++) begin
          rd(R_REPLAY, d);
          if (d < prev) begin
            $display("ERROR: CNT_REPLAY went back from %0d to %0d", prev, d);
            errors++;
          end
          prev = d;
        end
        if (prev == 0) begin
          $display("ERROR: CNT_REPLAY did not count");
          errors++;
        end
      end
    join

    if (errors != 0) $fatal(1, "FAIL: rivet_dbg_regs_tb (%0d errors)", errors);
    $display("PASS: rivet_dbg_regs_tb");
    $finish;
  end
endmodule

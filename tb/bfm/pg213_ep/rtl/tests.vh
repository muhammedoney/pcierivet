// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Test list for the PG213 Root Port test program (pci_exp_usrapp_tx).
// This file shadows the example's imports/tests.vh: scripts/regr/run_gate.ps1
// puts this directory ahead of the example's imports on +incdir. It keeps
// every example test and adds rivet_board_test0, which the board-level run
// selects with +TESTNAME.
//
// Included inside an if / else-if chain in pci_exp_usrapp_tx, so each test
// starts with "else if".

`include "sample_tests.vh"

else if (testname == "rivet_board_test0")
begin
  // Enumerate, write and read back one DW of BAR0 memory (32-bit, 64 KiB),
  // then read the debug page ID and LINK registers at BAR0 + 0x8000, 0x800C.
  board.RP.tx_usrapp.TSK_SIMULATION_TIMEOUT(10050);
  board.RP.tx_usrapp.TSK_SYSTEM_INITIALIZATION;
  board.RP.tx_usrapp.TSK_BAR_INIT;

  // Memory Space, Bus Master enable.
  board.RP.cfg_usrapp.TSK_WRITE_CFG_DW(32'h00000001, 32'h00000007, 4'b1110);

  if (board.RP.tx_usrapp.BAR_INIT_P_BAR_ENABLED[0] != 2'b10) begin
    testError = 1'b1;
    $display("[%t] : Rivet FAIL --- BAR0 is not a 32-bit memory BAR (enabled=%0d)",
             $realtime, board.RP.tx_usrapp.BAR_INIT_P_BAR_ENABLED[0]);
  end else begin
    board.RP.tx_usrapp.DATA_STORE[0] = 8'h5A;
    board.RP.tx_usrapp.DATA_STORE[1] = 8'hC3;
    board.RP.tx_usrapp.DATA_STORE[2] = 8'h96;
    board.RP.tx_usrapp.DATA_STORE[3] = 8'h0F;
    board.RP.tx_usrapp.TSK_TX_MEMORY_WRITE_32(board.RP.tx_usrapp.DEFAULT_TAG,
        board.RP.tx_usrapp.DEFAULT_TC, 11'd1,
        board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h10,
        4'h0, 4'hF, 1'b0);
    board.RP.tx_usrapp.TSK_TX_CLK_EAT(100);
    board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;

    board.RP.tx_usrapp.P_READ_DATA = 32'hffff_ffff;
    fork
      board.RP.tx_usrapp.TSK_TX_MEMORY_READ_32(board.RP.tx_usrapp.DEFAULT_TAG,
          board.RP.tx_usrapp.DEFAULT_TC, 11'd1,
          board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h10,
          4'h0, 4'hF);
      board.RP.tx_usrapp.TSK_WAIT_FOR_READ_DATA;
    join
    if (board.RP.tx_usrapp.P_READ_DATA != 32'h0F96_C35A) begin
      testError = 1'b1;
      $display("[%t] : Rivet FAIL --- BAR0 readback %x, expected 0f96c35a",
               $realtime, board.RP.tx_usrapp.P_READ_DATA);
    end else
      $display("[%t] : Rivet PASS --- BAR0 readback %x", $realtime,
               board.RP.tx_usrapp.P_READ_DATA);
    board.RP.tx_usrapp.TSK_TX_CLK_EAT(10);
    board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;

    board.RP.tx_usrapp.P_READ_DATA = 32'hffff_ffff;
    fork
      board.RP.tx_usrapp.TSK_TX_MEMORY_READ_32(board.RP.tx_usrapp.DEFAULT_TAG,
          board.RP.tx_usrapp.DEFAULT_TC, 11'd1,
          board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h8000,
          4'h0, 4'hF);
      board.RP.tx_usrapp.TSK_WAIT_FOR_READ_DATA;
    join
    if (board.RP.tx_usrapp.P_READ_DATA != 32'h5249_5654) begin
      testError = 1'b1;
      $display("[%t] : Rivet FAIL --- debug ID %x, expected 52495654",
               $realtime, board.RP.tx_usrapp.P_READ_DATA);
    end else
      $display("[%t] : Rivet PASS --- debug ID %x", $realtime,
               board.RP.tx_usrapp.P_READ_DATA);
    board.RP.tx_usrapp.TSK_TX_CLK_EAT(10);
    board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;

    board.RP.tx_usrapp.P_READ_DATA = 32'hffff_ffff;
    fork
      board.RP.tx_usrapp.TSK_TX_MEMORY_READ_32(board.RP.tx_usrapp.DEFAULT_TAG,
          board.RP.tx_usrapp.DEFAULT_TC, 11'd1,
          board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h800C,
          4'h0, 4'hF);
      board.RP.tx_usrapp.TSK_WAIT_FOR_READ_DATA;
    join
    // [11:9] PIPE rate 1 (5.0 GT/s), [8] link up, [5:0] LTSSM L0
    if (board.RP.tx_usrapp.P_READ_DATA != 32'h0000_0310) begin
      testError = 1'b1;
      $display("[%t] : Rivet FAIL --- LINK %x, expected 00000310 (L0 at 5.0 GT/s)",
               $realtime, board.RP.tx_usrapp.P_READ_DATA);
    end else
      $display("[%t] : Rivet PASS --- LINK %x (L0 at 5.0 GT/s)", $realtime,
               board.RP.tx_usrapp.P_READ_DATA);
  end

  if (testError == 1'b0)
    $display("[%t] : PASS - Test Completed Successfully", $realtime);
  else
    $display("[%t] : FAIL - Test FAILED due to previous error ", $realtime);
  $finish;
end

`ifdef RIVET_BFM_CLASSES
// RTL run (scripts/sim_bfm_pg213.ps1 -Dut rivet). Writes BAR0 memory in 1-, 2-
// and 8-DW requests and reads it back, reads 8 DW in one request, then hands
// the link to the board's Classes B to E and waits for them. Those classes
// seed DATA_STORE and make the Root Port send Completions, which clear
// P_READ_DATA, so they must not run while this program compares read data.
//
// The Root Port model sends DATA_STORE[3:0] in every DW of a multi-DW write,
// so a burst writes one value; the DW after each burst must stay 0.
else if (testname == "rivet_pio_classes_test0")
begin : rivet_pio_classes
  integer k;
  reg [31:0] exp_dw [0:12];   // BAR0 offset 0x10 + 4k
  reg [31:0] wr_dw;

  board.RP.tx_usrapp.TSK_SIMULATION_TIMEOUT(10050);
  board.RP.tx_usrapp.TSK_SYSTEM_INITIALIZATION;
  board.RP.tx_usrapp.TSK_BAR_INIT;
  // Memory Space, Bus Master enable.
  board.RP.cfg_usrapp.TSK_WRITE_CFG_DW(32'h00000001, 32'h00000007, 4'b1110);

  if (board.RP.tx_usrapp.BAR_INIT_P_BAR_ENABLED[0] != 2'b10) begin
    testError = 1'b1;
    $display("[%t] : Rivet FAIL --- BAR0 is not a 32-bit memory BAR (enabled=%0d)",
             $realtime, board.RP.tx_usrapp.BAR_INIT_P_BAR_ENABLED[0]);
  end else begin
    // 0x10: 1 DW. 0x14..0x18: 2 DW, 0x1C untouched. 0x20..0x3C: 8 DW, 0x40
    // untouched (the board's Class B writes 0x40..0x4C later).
    exp_dw[0] = 32'h0102_0304;
    exp_dw[1] = 32'hA1A2_A3A4;
    exp_dw[2] = 32'hA1A2_A3A4;
    exp_dw[3] = 32'h0000_0000;
    for (k = 4; k < 12; k = k + 1)
      exp_dw[k] = 32'hC05A_A500;
    exp_dw[12] = 32'h0000_0000;

    for (k = 0; k < 4; k = k + 1)
      board.RP.tx_usrapp.DATA_STORE[k] = exp_dw[0][8*k +: 8];
    board.RP.tx_usrapp.TSK_TX_MEMORY_WRITE_32(board.RP.tx_usrapp.DEFAULT_TAG,
        board.RP.tx_usrapp.DEFAULT_TC, 11'd1,
        board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h10, 4'h0, 4'hF, 1'b0);
    board.RP.tx_usrapp.TSK_TX_CLK_EAT(100);
    board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;

    for (k = 0; k < 4; k = k + 1)
      board.RP.tx_usrapp.DATA_STORE[k] = exp_dw[1][8*k +: 8];
    board.RP.tx_usrapp.TSK_TX_MEMORY_WRITE_32(board.RP.tx_usrapp.DEFAULT_TAG,
        board.RP.tx_usrapp.DEFAULT_TC, 11'd2,
        board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h14, 4'hF, 4'hF, 1'b0);
    board.RP.tx_usrapp.TSK_TX_CLK_EAT(100);
    board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;

    for (k = 0; k < 4; k = k + 1)
      board.RP.tx_usrapp.DATA_STORE[k] = exp_dw[4][8*k +: 8];
    board.RP.tx_usrapp.TSK_TX_MEMORY_WRITE_32(board.RP.tx_usrapp.DEFAULT_TAG,
        board.RP.tx_usrapp.DEFAULT_TC, 11'd8,
        board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h20, 4'hF, 4'hF, 1'b0);
    board.RP.tx_usrapp.TSK_TX_CLK_EAT(100);
    board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;

    for (k = 0; k < 13; k = k + 1) begin
      board.RP.tx_usrapp.P_READ_DATA = 32'hffff_ffff;
      fork
        board.RP.tx_usrapp.TSK_TX_MEMORY_READ_32(board.RP.tx_usrapp.DEFAULT_TAG,
            board.RP.tx_usrapp.DEFAULT_TC, 11'd1,
            board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h10 + 4*k, 4'h0, 4'hF);
        board.RP.tx_usrapp.TSK_WAIT_FOR_READ_DATA;
      join
      if (board.RP.tx_usrapp.P_READ_DATA != exp_dw[k]) begin
        testError = 1'b1;
        $display("[%t] : Rivet FAIL --- BAR0+0x%02h read %x, expected %x", $realtime,
                 8'h10 + 4*k, board.RP.tx_usrapp.P_READ_DATA, exp_dw[k]);
      end
      board.RP.tx_usrapp.TSK_TX_CLK_EAT(10);
      board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;
    end

    // Distinct DW at 0x20..0x3C, one write each, then one 8-DW read. The Root
    // Port keeps the last two DW of a Completion: P_READ_DATA_2 the second to
    // last, P_READ_DATA the last.
    for (k = 0; k < 8; k = k + 1) begin
      wr_dw = {8'hD0 + k[7:0], 8'h5A, 8'hA5, k[7:0]};
      board.RP.tx_usrapp.DATA_STORE[0] = wr_dw[7:0];
      board.RP.tx_usrapp.DATA_STORE[1] = wr_dw[15:8];
      board.RP.tx_usrapp.DATA_STORE[2] = wr_dw[23:16];
      board.RP.tx_usrapp.DATA_STORE[3] = wr_dw[31:24];
      board.RP.tx_usrapp.TSK_TX_MEMORY_WRITE_32(board.RP.tx_usrapp.DEFAULT_TAG,
          board.RP.tx_usrapp.DEFAULT_TC, 11'd1,
          board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h20 + 4*k, 4'h0, 4'hF, 1'b0);
      board.RP.tx_usrapp.TSK_TX_CLK_EAT(100);
      board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;
    end
    board.RP.tx_usrapp.P_READ_DATA   = 32'hffff_ffff;
    board.RP.tx_usrapp.P_READ_DATA_2 = 32'hffff_ffff;
    fork
      board.RP.tx_usrapp.TSK_TX_MEMORY_READ_32(board.RP.tx_usrapp.DEFAULT_TAG,
          board.RP.tx_usrapp.DEFAULT_TC, 11'd8,
          board.RP.tx_usrapp.BAR_INIT_P_BAR[0][31:0] + 32'h20, 4'hF, 4'hF);
      board.RP.tx_usrapp.TSK_WAIT_FOR_READ_DATA;
    join
    if ((board.RP.tx_usrapp.P_READ_DATA_2 != 32'hD65A_A506) ||
        (board.RP.tx_usrapp.P_READ_DATA   != 32'hD75A_A507)) begin
      testError = 1'b1;
      $display("[%t] : Rivet FAIL --- 8 DW read ends %x %x, expected d65aa506 d75aa507",
               $realtime, board.RP.tx_usrapp.P_READ_DATA_2, board.RP.tx_usrapp.P_READ_DATA);
    end
    board.RP.tx_usrapp.TSK_TX_CLK_EAT(10);
    board.RP.tx_usrapp.DEFAULT_TAG = board.RP.tx_usrapp.DEFAULT_TAG + 1;

    if (testError == 1'b0)
      $display("[%t] : Rivet PASS --- BAR0 1, 2 and 8 DW writes and an 8 DW read", $realtime);
  end

  board.host_pio_done = 1'b1;
  wait (board.classes_done === 1'b1);
  if (board.classes_ok !== 1'b1) begin
    testError = 1'b1;
    $display("[%t] : Rivet FAIL --- board classes", $realtime);
  end

  if (testError == 1'b0)
    $display("[%t] : PASS - Test Completed Successfully", $realtime);
  else
    $display("[%t] : FAIL - Test FAILED due to previous error ", $realtime);
  $finish;
end
`endif

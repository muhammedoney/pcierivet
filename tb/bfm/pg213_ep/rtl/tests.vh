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
  // then read the debug page ID at BAR0 + 0x8000.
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
  end

  if (testError == 1'b0)
    $display("[%t] : PASS - Test Completed Successfully", $realtime);
  else
    $display("[%t] : FAIL - Test FAILED due to previous error ", $realtime);
  $finish;
end

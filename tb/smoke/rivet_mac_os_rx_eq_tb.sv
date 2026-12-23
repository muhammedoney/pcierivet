// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// rivet_mac_os_rx at 2.5 and 5.0 GT/s: EQ TS1 and EQ TS2 (Tables 4-5, 4-6).
// Symbol 6 then holds bit 7 = 1, the Transmitter Preset in bits 6:3 and the
// Receiver Preset Hint in bits 2:0; symbols 7 to 15 hold the TS identifier.
//   1. Eight standard TS2s count, and give no preset.
//   2. Eight EQ TS2s count, on both symbol phases, with the preset of each lane.
//   3. Eight EQ TS1s count as TS1s.
//   4. A standard TS2 after EQ TS2s takes the presets back.
//   5. Symbol 6 without bit 7 that is no identifier: no TS.
//   6. An EQ TS2 cut short after 15 symbols ends the run.
//   7. Standard TS2s with inverted polarity still count as inverted.

`timescale 1ns/1ps

module rivet_mac_os_rx_eq_tb;
  import rivet_pkg::*;

  localparam int unsigned LANES = 4;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #2 clk = ~clk;

  logic [16*LANES-1:0] data = '0;
  logic [2*LANES-1:0]  datak = '0;
  logic                clr = 1'b0;
  logic                ts1_all, ts2_all, ts2_any;
  logic [LANES-1:0]    inverted;
  logic [LANES-1:0]    pre_vld;
  logic [4*LANES-1:0]  pre;
  logic [7:0]          rate_id;

  rivet_mac_os_rx #(.LANES (LANES), .PIPE_DATA_WIDTH (16)) u_dut (
    .pclk_i (clk), .rst_ni (rst_n), .rate_i (RIVET_PIPE_RATE_GEN1),
    .sym_data_i (data), .sym_datak_i (datak), .sym_valid_i ('1),
    .rxstatus_i ('0), .lane_en_i ('1), .capture_clr_i (clr),
    .ts_lock_all_o (ts1_all), .ts2_cfg_all_o (ts2_all), .ts2_cfg_any_o (ts2_any),
    .rx_rate_id_o (rate_id),
    .rx_eq_preset_vld_o (pre_vld), .rx_eq_preset_o (pre),
    .polarity_inverted_o (inverted), .dll_rx_ready_i (1'b1)
  );

  int errors = 0;

  task automatic check(input logic ok, input string what);
    if (!ok) begin
      errors++;
      $display("FAIL: %s (lock=%0b ts2=%0b/%0b vld=%b preset=%h inv=%b rate=%h)", what,
               ts1_all, ts2_all, ts2_any, pre_vld, pre, inverted, rate_id);
    end else
      $display("ok:   %s", what);
  endtask

  // Symbols waiting for the 16-bit PIPE, so sets can start on either phase.
  logic [8:0] hold [LANES];
  logic       have = 1'b0;

  task automatic put(input logic [8:0] s [LANES]);
    if (!have) begin
      hold = s;
      have = 1'b1;
    end else begin
      for (int l = 0; l < LANES; l++) begin
        data[16*l +: 16] = {s[l][7:0], hold[l][7:0]};
        datak[2*l +: 2]  = {s[l][8], hold[l][8]};
      end
      have = 1'b0;
      @(negedge clk);
    end
  endtask

  // n sets; sym6 per lane; len 15 leaves out symbol 15.
  task automatic send(input int n, input logic [7:0] id, input logic [7:0] sym6 [LANES],
                      input int len = 16);
    logic [8:0] s [LANES];
    repeat (n)
      for (int i = 0; i < len; i++) begin
        for (int l = 0; l < LANES; l++)
          case (i)
            0:       s[l] = {1'b1, RIVET_SYM_COM};
            1:       s[l] = 9'h000;
            2:       s[l] = {1'b0, 8'(l)};
            3:       s[l] = {1'b0, 8'hFF};
            4:       s[l] = {1'b0, 8'h8E};
            5:       s[l] = 9'h000;
            6:       s[l] = {1'b0, sym6[l]};
            default: s[l] = {1'b0, id};
          endcase
        put(s);
      end
  endtask

  // The pipeline drains on data symbols that are no idle and no TS.
  task automatic drain();
    logic [8:0] s [LANES];
    for (int l = 0; l < LANES; l++) s[l] = 9'h011;
    repeat (8) put(s);
  endtask

  task automatic clear();
    logic [8:0] s [LANES];
    for (int l = 0; l < LANES; l++) s[l] = 9'h011;
    repeat (40) put(s);
    clr = 1'b1;
    @(negedge clk);
    clr = 1'b0;
  endtask

  // Presets 4, 7, 0 and 5; hints differ and do not matter.
  localparam logic [7:0] EQ [LANES]  = '{8'hA0, 8'hB9, 8'h82, 8'hAF};
  localparam logic [7:0] ID1 [LANES] = '{default: RIVET_SYM_TS1_ID};
  localparam logic [7:0] ID2 [LANES] = '{default: RIVET_SYM_TS2_ID};
  localparam logic [7:0] BAD [LANES] = '{default: 8'h20};
  localparam logic [7:0] INV [LANES] = '{default: RIVET_SYM_TS2_ID_INV};

  initial begin
    repeat (4) @(negedge clk);
    rst_n = 1'b1;
    clear();

    send(8, RIVET_SYM_TS2_ID, ID2);
    drain();
    check(ts2_all && (pre_vld == '0) && (rate_id == 8'h8E), "eight standard TS2s, no preset");

    for (int phase = 0; phase < 2; phase++) begin
      logic [8:0] odd [LANES];
      clear();
      for (int l = 0; l < LANES; l++) odd[l] = 9'h011;
      if (phase == 1) put(odd);
      send(7, RIVET_SYM_TS2_ID, EQ);
      drain();
      check(!ts2_any, "seven EQ TS2s are not enough");
      clear();
      send(8, RIVET_SYM_TS2_ID, EQ);
      drain();
      check(ts2_all && (pre_vld == '1) && (pre == {4'd5, 4'd0, 4'd7, 4'd4}) &&
            (rate_id == 8'h8E) && (inverted == '0), "eight EQ TS2s and their presets");
    end

    clear();
    send(8, RIVET_SYM_TS1_ID, EQ);
    drain();
    check(ts1_all && !ts2_any, "eight EQ TS1s count as TS1s");
    clear();
    send(8, RIVET_SYM_TS1_ID, ID1);
    drain();
    check(ts1_all && !ts2_any, "eight standard TS1s");

    clear();
    send(2, RIVET_SYM_TS2_ID, EQ);
    send(1, RIVET_SYM_TS2_ID, ID2);
    drain();
    check(pre_vld == '0, "a standard TS2 takes the presets back");

    clear();
    send(8, RIVET_SYM_TS2_ID, BAD);
    drain();
    check(!ts2_any, "symbol 6 without bit 7 is no TS");

    clear();
    send(7, RIVET_SYM_TS2_ID, EQ);
    send(1, RIVET_SYM_TS2_ID, EQ, 15);
    send(1, RIVET_SYM_TS2_ID, EQ);
    drain();
    check(!ts2_any, "a cut EQ TS2 ends the run");

    clear();
    send(8, RIVET_SYM_TS2_ID_INV, INV);
    drain();
    check(ts2_all && (inverted == '1) && (pre_vld == '0), "inverted standard TS2s");

    if (errors != 0) $fatal(1, "FAIL: rivet_mac_os_rx_eq_tb (%0d errors)", errors);
    $display("PASS: rivet_mac_os_rx_eq_tb");
    $finish;
  end
endmodule : rivet_mac_os_rx_eq_tb

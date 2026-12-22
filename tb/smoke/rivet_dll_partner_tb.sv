// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// rivet_dll against a hand-driven link partner:
//   Nak   one bad TLP with good ones already behind it brings one Nak, the
//         replay delivers every TLP once, and a later fault is Naked again.
//   FC    initialization completes when the partner is a step ahead: its first
//         TLP arrives before all three InitFC2s, or an InitFC1 was lost and it
//         now sends InitFC2 (3.3.1: InitFC2 also counts in FC_INIT1, and any
//         InitFC2, UpdateFC or TLP ends FC_INIT2).

`timescale 1ns/1ps

module rivet_dll_partner_tb;
  import rivet_pkg::*;

`ifndef RIVET_TB_TL_W
  `define RIVET_TB_TL_W 64
`endif
  localparam int unsigned TL_W = `RIVET_TB_TL_W;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #2 clk = ~clk;

  rivet_dll_mac_tx_beat_t txb;
  rivet_dll_mac_rx_beat_t rxb = '0;
  logic                   txv, rxr;
  logic                   rxv = 1'b0;
  rivet_mac_dll_sb_t      sb = '0;
  rivet_tl_dll_fc_sb_t    tfc = '0;
  rivet_dll_tl_fc_sb_t    dfc;
  logic                   rx_last, rx_v;

  rivet_dll #(
    .LANES (4), .PIPE_DATA_WIDTH (16), .TL_DATA_W (TL_W), .TX_DATA_W (TL_W)
  ) u_dut (
    .pclk_i (clk), .rst_ni (rst_n),
    .dll_tx_beat_o (txb), .dll_tx_valid_o (txv), .dll_tx_ready_i (1'b1),
    .dll_rx_beat_i (rxb), .dll_rx_valid_i (rxv), .dll_rx_ready_o (rxr),
    .mac_to_dll_sb_i (sb), .pm_enter_l1_o (), .pm_enter_l23_o (), .dll_to_mac_sb_o (),
    .tl_to_dll_fc_i (tfc), .dll_to_tl_fc_o (dfc),
    .tl_tx_tdata_i ('0), .tl_tx_tkeep_i ('0), .tl_tx_tlast_i (1'b0),
    .tl_tx_tvalid_i (1'b0), .tl_tx_tready_o (),
    .tl_rx_tdata_o (), .tl_rx_tkeep_o (), .tl_rx_tlast_o (rx_last),
    .tl_rx_tvalid_o (rx_v), .tl_rx_tready_i (1'b1),
    .tl_rx_seq_o (), .tl_rx_abort_o (), .tl_rx_malf_o (),
    .dbg_event_o (), .cor_err_o ()
  );

  int errors = 0;
  int n_nak = 0;
  int n_tlp = 0;

  always @(posedge clk) if (rst_n) begin
    if (txv && txb.sop && (txb.pkt_type == RIVET_MAC_PKT_DLLP) && (txb.data[7:0] == 8'h10))
      n_nak++;
    if (rx_v && rx_last) n_tlp++;
  end

  task automatic check(input string what, input int got, input int want);
    if (got != want) begin
      errors++;
      $display("FAIL: %s: %0d, expected %0d", what, got, want);
    end else
      $display("ok:   %s: %0d", what, got);
  endtask

  // Hold a beat until it is taken. A DLL that never takes it loses the beat, as
  // the MAC's one-entry DLLP slot would.
  task automatic beat(input logic [63:0] d, input logic [7:0] k, input logic s, input logic e,
                      input rivet_mac_pkt_type_e t);
    int waited = 0;
    @(negedge clk);
    rxb = '0;
    rxb.data[63:0] = d;
    rxb.keep[7:0]  = k;
    rxb.sop = s;
    rxb.eop = e;
    rxb.pkt_type = t;
    rxv = 1'b1;
    #1;
    while (!rxr && (waited < 2000)) begin
      @(negedge clk);
      #1 waited++;
    end
    @(posedge clk);
    #1 rxv = 1'b0;
  endtask

  // kind: 4/5/6 InitFC1 P/NP/Cpl, C/D/E InitFC2, 8/9/A UpdateFC
  task automatic fc(input logic [3:0] kind);
    logic [31:0] b;
    b = {8'h40, 8'h00, 8'h02, kind, 4'h0};
    beat({16'h0, rivet_dllp_crc16_par(b), b}, 8'h3F, 1'b1, 1'b1, RIVET_MAC_PKT_DLLP);
  endtask

  // MWr, 1 DW: 2 sequence + 16 TLP + 4 LCRC bytes.
  task automatic tlp(input logic [11:0] seq, input bit bad = 1'b0);
    logic [7:0]  by [24];
    logic [31:0] c;
    foreach (by[i]) by[i] = 8'h00;
    by[0] = {4'h0, seq[11:8]};
    by[1] = seq[7:0];
    by[2] = 8'h40;
    by[5] = 8'h01;
    by[9] = 8'h0F;
    by[14] = seq[7:0];
    c = 32'hFFFF_FFFF;
    for (int i = 0; i < 18; i++) c = rivet_crc32_fold(c, 64'(by[i]), 4'd1);
    c = ~c ^ 32'(bad);
    for (int i = 0; i < 4; i++) by[18 + i] = c[8*i +: 8];
    for (int w = 0; w < 3; w++)
      beat({by[8*w+7], by[8*w+6], by[8*w+5], by[8*w+4], by[8*w+3], by[8*w+2], by[8*w+1], by[8*w]},
           (w == 2) ? 8'h3F : 8'hFF, w == 0, w == 2, RIVET_MAC_PKT_TLP);
  endtask

  task automatic link_up();
    rst_n = 1'b0;
    rxv   = 1'b0;
    sb    = '0;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    tfc.ca.ph = 8'd8;   tfc.ca.pd = 12'd64;
    tfc.ca.nph = 8'd8;  tfc.ca.npd = 12'd64;
    tfc.ca.cplh_inf = 1'b1;
    tfc.ca.cpld_inf = 1'b1;
    sb.link_up          = 1'b1;
    sb.accept_dll_tlp   = 1'b1;
    sb.ltssm_state      = RIVET_LTSSM_L0;
    sb.negotiated_width = 3'd4;
    sb.negotiated_speed = 2'd1;
    sb.pipe_rate        = 3'd1;
    n_nak = 0;
    n_tlp = 0;
    repeat (5) @(posedge clk);
  endtask

  task automatic settle(input int n = 3000);
    repeat (n) @(posedge clk);
  endtask

  initial begin
    // One bad TLP, seven good ones in flight behind it, then the replay.
    link_up();
    fc(4'h4); fc(4'h5); fc(4'h6); fc(4'hC); fc(4'hD); fc(4'hE);
    settle();
    tlp(12'd0);
    tlp(12'd1, 1'b1);
    for (int s = 2; s < 9; s++) tlp(12'(s));
    settle(300);
    check("Naks for one bad TLP with 7 behind it", n_nak, 1);
    check("TLPs delivered before the replay", n_tlp, 1);
    for (int s = 1; s < 9; s++) tlp(12'(s));
    settle(300);
    check("TLPs delivered after the replay", n_tlp, 9);
    check("Naks after the replay", n_nak, 1);
    tlp(12'd9, 1'b1);
    settle(300);
    check("Naks after a second bad TLP", n_nak, 2);
    tlp(12'd9);
    settle(300);
    check("TLPs delivered in all", n_tlp, 10);

    // The partner left FC_INIT2 on the first InitFC2 and sent a TLP.
    link_up();
    fc(4'h4); fc(4'h5); fc(4'h6); fc(4'hC);
    tlp(12'd0);
    settle();
    check("TLP before the InitFC2 set: dl_up", int'(dfc.dl_up), 1);
    check("TLP before the InitFC2 set: delivered", n_tlp, 1);

    // Both InitFC2s that were sent got lost: a TLP comes first.
    link_up();
    fc(4'h4); fc(4'h5); fc(4'h6);
    settle(200);
    tlp(12'd0);
    settle();
    check("TLP with no InitFC2 at all: dl_up", int'(dfc.dl_up), 1);
    check("TLP with no InitFC2 at all: delivered", n_tlp, 1);

    // InitFC2-Cpl lost, infinite credits: no UpdateFC-Cpl ever comes.
    link_up();
    fc(4'h4); fc(4'h5); fc(4'h6); fc(4'hC); fc(4'hD);
    settle();
    check("InitFC2-Cpl lost: dl_up", int'(dfc.dl_up), 1);

    // InitFC1-Cpl lost: the partner has gone on to InitFC2.
    link_up();
    fc(4'h4); fc(4'h5);
    repeat (3) begin fc(4'hC); fc(4'hD); fc(4'hE); end
    settle();
    check("InitFC1-Cpl lost: dl_up", int'(dfc.dl_up), 1);

    // Not before the partner's limits are known.
    link_up();
    fc(4'h4); fc(4'h5);
    settle();
    check("InitFC1-Cpl never sent: dl_up", int'(dfc.dl_up), 0);

    if (errors != 0) $fatal(1, "FAIL: rivet_dll_partner_tb (%0d errors)", errors);
    $display("PASS: rivet_dll_partner_tb TL_W=%0d", TL_W);
    $finish;
  end
endmodule : rivet_dll_partner_tb

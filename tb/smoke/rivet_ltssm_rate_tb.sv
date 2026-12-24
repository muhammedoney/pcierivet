// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// rivet_ltssm at 5.0 GT/s when the link does not hold there:
//   1. The speed change is done, but no TS arrives at 5.0 GT/s. After the
//      Recovery.RcvrLock timeout the port goes back to 2.5 GT/s and L0, not to
//      Detect (4.2.6.4.1).
//   2. The same from a working 5.0 GT/s link that loses the partner's TSs.
//   3. Nothing at 2.5 GT/s either: Detect.
//   4. Hot Reset at 5.0 GT/s: Detect.Quiet first returns to 2.5 GT/s and stays
//      at least 1 ms (4.2.6.1.1), with the rate change finished before the
//      power state changes, even though the partner is not electrically idle.
//   5. Timeouts keep their length in time: PCLK is twice as fast at 5.0 GT/s.
//   6. A partner that also advertises 8.0 GT/s changes nothing for a Gen2 port.
//   7. Out of Detect, L1 and L0s the PHY is woken in steps: TxDetectRx low,
//      then P0, and Electrical Idle until the PHY reports P0 with PhyStatus.
//      A partner that leaves L1 at once does not change that.
//   8. A PHY that never reports a power state change does not stop the link.
// With GEN=3, the target of a speed change is the highest rate both sides
// advertise, in one step (4.2.6.4.2):
//   9. 2.5 GT/s to 8.0 GT/s, without 5.0 GT/s in between.
//  10. A partner that advertises 5.0 GT/s only: 5.0 GT/s. Once it advertises
//      8.0 GT/s too: 5.0 GT/s to 8.0 GT/s.
//
// The partner here is behavioral: it presents the receive flags each state
// waits for, unless it is told to be silent at a rate.

`timescale 1ns/1ps

module rivet_ltssm_rate_tb #(
  parameter int unsigned GEN = 2
);
  import rivet_pkg::*;

  localparam int unsigned LANES   = 4;
  localparam int unsigned T_LOCK  = 3000;
  localparam int unsigned T_HOT   = 1000;
  localparam int unsigned T_1MS   = 700;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #2 clk = ~clk;

  rivet_ltssm_state_e st;
  logic [2:0]         rate;
  logic [1:0]         powerdown;
  logic               txdetectrx, link_up, os_clr;
  logic [LANES-1:0]   txelecidle;
  logic [11:0]        os_cnt;
  logic [2:0]         os_div;
  logic [LANES-1:0]   phystatus = '0;
  logic [LANES-1:0]   rx_detected = '0;

  // Test knobs
  logic mute_g2 = 1'b0;     // the partner is not heard at 5.0 GT/s
  logic mute_g1 = 1'b0;     // ... nor at 2.5 GT/s
  logic rx_err = 1'b0;      // forces Recovery from L0
  logic hot_reset = 1'b0;   // the partner's TS1s carry Hot Reset
  logic spd_bit = 1'b1;     // the partner asks for a speed change
  logic [6:0] adv = 7'h06;  // data rates the partner advertises
  logic rx_ei = 1'b0;       // the partner is electrically idle
  logic pm_l1 = 1'b0;       // the data link layer asks for L1
  logic l0s = 1'b0;         // ... for L0s
  logic pd_mute = 1'b0;     // the PHY does not report power state changes

  wire heard = (rate == RIVET_PIPE_RATE_GEN1) ? !mute_g1 : !mute_g2;
  wire in_pol_a = (st == RIVET_LTSSM_POLLING_ACTIVE);
  wire in_pol_c = (st == RIVET_LTSSM_POLLING_CONFIGURATION);
  wire in_link  = (st == RIVET_LTSSM_CFG_LINKWIDTH_START);
  wire in_lane  = (st == RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT) || (st == RIVET_LTSSM_CFG_LANENUM_WAIT) ||
                  (st == RIVET_LTSSM_CFG_LANENUM_ACCEPT);
  wire in_cmpl  = (st == RIVET_LTSSM_CFG_COMPLETE);
  wire in_lock  = (st == RIVET_LTSSM_RECOVERY_RCVRLOCK);
  wire in_rcfg  = (st == RIVET_LTSSM_RECOVERY_RCVRCFG);
  wire in_idle  = (st == RIVET_LTSSM_CFG_IDLE) || (st == RIVET_LTSSM_RECOVERY_IDLE);
  wire in_rec   = in_lock || in_rcfg;

  rivet_ltssm #(
    .MODE (RIVET_MODE_EP), .GEN (GEN), .SPEED_CHANGE_EN (1'b1), .LANES (LANES),
    .T_DETECT_QUIET_CYC (5000), .T_DETECT_RETRY_CYC (5000),
    .T_DETECT_RATE_CYC (T_1MS),
    .T_POLL_ACTIVE_CYC (5000), .T_POLL_CFG_CYC (5000), .T_CONFIG_CYC (5000),
    .T_CFG_COMPLETE_CYC (5000), .T_CFG_IDLE_CYC (5000),
    .T_RCVRLOCK_CYC (T_LOCK), .T_SPEED_CYC (3000),
    .T_HOT_RESET_CYC (T_HOT), .T_DISABLED_CYC (1000),
    .N_TS1_POLLING (16)
  ) u_dut (
    .pclk_i (clk), .rst_ni (rst_n),
    .phystatus_i (phystatus), .rx_detected_i (rx_detected),
    // The partner keeps transmitting, except where a test makes it idle.
    .rxelecidle_i ({LANES{rx_ei}}), .rxvalid_i ('1),
    .ts1_pad_all_i (heard && in_pol_a), .ts1_pad_any_i (heard && in_pol_a),
    .ts2_pad_all_i (heard && in_pol_c), .ts2_pad_any_i (heard && in_pol_c),
    .ts1_link_all_i (heard && in_link), .ts1_link_any_i (heard && in_link),
    .ts1_lane_all_i (heard && (in_lane || in_lock)), .ts1_lane_any_i (heard && (in_lane || in_lock)),
    .ts2_cfg_all_i (heard && (in_cmpl || in_rcfg)), .ts2_cfg_any_i (heard && (in_cmpl || in_rcfg)),
    .ts_lock_all_i (heard && in_rec),
    .idle_all_i (heard && in_idle), .idle_any_i (heard && in_idle), .idle_sym_any_i (heard && in_idle),
    .ts_rx_any_i (1'b0),
    .ts1_link_lanes_i ('1), .ts1_lane_lanes_i ('1),
    .rx_link_num_i (8'h00), .rx_lane_num_i ({8'd3, 8'd2, 8'd1, 8'd0}),
    .rx_rate_id_i ({heard && spd_bit && in_rec, adv}),
    .rx_train_ctrl_i ({7'h00, hot_reset}), .rx_n_fts_i (8'h20),
    .polarity_inverted_i ('0),
    .deskew_done_i (1'b1), .rx_err_i (rx_err), .nak_storm_i (1'b0),
    .aspm_l0s_req_i (l0s), .aspm_l1_req_i (1'b0), .pm_enter_l1_i (pm_l1),
    .hot_reset_req_i (1'b0), .link_disable_req_i (1'b0),
    .os_cnt_clr_o (os_clr), .os_sent_cnt_i (os_cnt),
    .txdetectrx_o (txdetectrx), .txelecidle_o (txelecidle), .powerdown_o (powerdown), .rate_o (rate),
    .ltssm_state_o (st), .link_up_o (link_up)
  );

  // One ordered set every 8 PCLK.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n || os_clr) begin
      os_cnt <= '0;
      os_div <= '0;
    end else begin
      os_div <= os_div + 3'd1;
      if ((os_div == 3'd7) && (os_cnt != 12'hFFF)) os_cnt <= os_cnt + 12'd1;
    end

  // PHY: PhyStatus 20 PCLK after a TxDetectRx, a rate or a power state change.
  // It does one thing at a time: a second request before that is an error. So is
  // a transmitter that leaves Electrical Idle before the PHY has reported P0.
  int         errors = 0;
  int         phy_busy = 0;
  logic       phy_det = 1'b0;
  logic       p0_ok = 1'b0;       // the PHY has reported P0
  logic       tx_bad_q = 1'b0;
  logic       det_q = 1'b0;
  logic [2:0] rate_q = '0;
  logic [1:0] pd_q = 2'b10;
  int         dq_cycles = 0;      // length of the last stay in Detect.Quiet
  int         lock_cycles = 0;    // ... and in Recovery.RcvrLock
  int         n_detect = 0;       // entries into Detect.Quiet
  rivet_ltssm_state_e st_q = RIVET_LTSSM_DETECT_QUIET;

  always @(posedge clk) if (!rst_n) begin
    phystatus   <= '0;
    rx_detected <= '0;
    phy_busy    <= 0;
    rate_q      <= '0;
    pd_q        <= 2'b10;
    det_q       <= 1'b0;
    p0_ok       <= 1'b0;
    tx_bad_q    <= 1'b0;
    st_q        <= RIVET_LTSSM_DETECT_QUIET;
  end else begin
    phystatus   <= '0;
    rx_detected <= '0;
    if (phy_busy != 0) begin
      phy_busy <= phy_busy - 1;
      if (phy_busy == 1) begin
        phystatus   <= '1;
        rx_detected <= {LANES{phy_det}};
        if (powerdown == RIVET_PIPE_P0) p0_ok <= 1'b1;
      end
    end
    if (powerdown != RIVET_PIPE_P0) p0_ok <= 1'b0;
    tx_bad_q <= (txelecidle != '1) && !p0_ok && !pd_mute;
    if ((txelecidle != '1) && !p0_ok && !pd_mute && !tx_bad_q) begin
      errors++;
      $display("FAIL: %0t: transmits in %s before the PHY has reported P0", $time, st.name());
    end
    if ((powerdown != pd_q) && (det_q || txdetectrx)) begin
      errors++;
      $display("FAIL: %0t: PowerDown %b->%b in %s while TxDetectRx is on", $time, pd_q, powerdown, st.name());
    end
    if ((powerdown != pd_q) && pd_mute) begin
      if (rate != rate_q) phy_busy <= 20;
    end else if ((rate != rate_q) || (powerdown != pd_q) || (txdetectrx && !det_q)) begin
      if ((phy_busy != 0) || ((rate != rate_q) && (powerdown != pd_q))) begin
        errors++;
        $display("FAIL: %0t: PHY request in %s while another is open (rate %0d->%0d, PowerDown %b->%b, detect %0b)",
                 $time, st.name(), rate_q, rate, pd_q, powerdown, txdetectrx);
      end
      phy_busy <= 20;
      phy_det  <= txdetectrx && !det_q;
    end
    rate_q <= rate;
    pd_q   <= powerdown;
    det_q  <= txdetectrx;

    st_q <= st;
    if (st == RIVET_LTSSM_DETECT_QUIET)
      dq_cycles <= (st_q == st) ? dq_cycles + 1 : 1;
    if ((st == RIVET_LTSSM_DETECT_QUIET) && (st_q != st))
      n_detect <= n_detect + 1;
    if (in_lock) lock_cycles <= (st_q == st) ? lock_cycles + 1 : 1;
  end

  task automatic fail(input string what);
    errors++;
    $display("FAIL: %0t: %s (state %s, rate %0d)", $time, what, st.name(), rate);
  endtask

  task automatic wait_st(input rivet_ltssm_state_e want, input int max, input string what);
    int n = 0;
    while ((st != want) && (n < max)) begin
      @(negedge clk);
      n++;
    end
    if (st != want) fail({"never reached ", what});
  endtask

  task automatic retrain();
    @(negedge clk) rx_err = 1'b1;
    @(negedge clk);
    @(negedge clk) rx_err = 1'b0;
  endtask

  task automatic to_gen2();
    wait_st(RIVET_LTSSM_L0, 60000, "L0");
    retrain();
    wait_st(RIVET_LTSSM_RECOVERY_SPEED, 5000, "Recovery.Speed");
    wait_st(RIVET_LTSSM_L0, 20000, "L0 at 5.0 GT/s");
    if (rate != RIVET_PIPE_RATE_GEN2) fail("not at 5.0 GT/s");
  endtask

  // From L0 through Recovery.Speed: the new rate, and no other on the way.
  task automatic change_to(input logic [2:0] want, input string what);
    logic [2:0] from;
    int n = 0;
    from = rate;
    retrain();
    wait_st(RIVET_LTSSM_RECOVERY_SPEED, 5000, "Recovery.Speed");
    while ((st == RIVET_LTSSM_RECOVERY_SPEED) && (n < 5000)) begin
      @(negedge clk);
      n++;
      if ((rate != from) && (rate != want)) begin
        fail({what, ": wrong rate"});
        return;
      end
    end
    if (rate != want) fail({what, ": rate not changed"});
  endtask

  int n0;

  if (GEN >= 3) initial begin
    // 9. 2.5 GT/s to 8.0 GT/s.
    adv = 7'h0E;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    wait_st(RIVET_LTSSM_L0, 60000, "L0");
    change_to(RIVET_PIPE_RATE_GEN3, "2.5 to 8.0 GT/s");
    if (st != RIVET_LTSSM_RCVRY_EQ0) fail("no equalization after the change to 8.0 GT/s");
    if (errors == 0) $display("ok:   2.5 to 8.0 GT/s");

    // 10. 5.0 GT/s first, because the partner advertises no more.
    @(negedge clk) rst_n = 1'b0;
    adv = 7'h06;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    wait_st(RIVET_LTSSM_L0, 60000, "L0");
    change_to(RIVET_PIPE_RATE_GEN2, "2.5 to 5.0 GT/s");
    wait_st(RIVET_LTSSM_L0, 20000, "L0 at 5.0 GT/s");
    adv = 7'h0E;
    change_to(RIVET_PIPE_RATE_GEN3, "5.0 to 8.0 GT/s");
    if (errors != 0) $fatal(1, "FAIL: rivet_ltssm_rate_tb GEN=3 (%0d errors)", errors);
    $display("ok:   2.5 to 5.0 to 8.0 GT/s");
    $display("PASS: rivet_ltssm_rate_tb GEN=3");
    $finish;
  end else initial begin
    repeat (5) @(negedge clk);
    rst_n = 1'b1;

    // 1. The change to 5.0 GT/s fails.
    wait_st(RIVET_LTSSM_L0, 60000, "L0");
    repeat (20) @(negedge clk);
    n0 = n_detect;
    mute_g2 = 1'b1;
    retrain();
    wait_st(RIVET_LTSSM_RECOVERY_SPEED, 5000, "Recovery.Speed");
    wait_st(RIVET_LTSSM_RECOVERY_RCVRLOCK, 5000, "Recovery.RcvrLock at 5.0 GT/s");
    if (rate != RIVET_PIPE_RATE_GEN2) fail("no change to 5.0 GT/s");
    wait_st(RIVET_LTSSM_L0, 30000, "L0 after a failed speed change");
    if (rate != RIVET_PIPE_RATE_GEN1) fail("L0 at the wrong rate after a failed speed change");
    if (n_detect != n0) fail("went through Detect after a failed speed change");
    if (!link_up) fail("link down after a failed speed change");
    repeat (500) @(negedge clk);
    if (st != RIVET_LTSSM_L0) fail("did not stay in L0 at 2.5 GT/s");
    $display("ok:   failed speed change");

    // 2. A working 5.0 GT/s link stops being heard. 5. Timeout length.
    mute_g2 = 1'b0;
    to_gen2();
    spd_bit = 1'b0;
    mute_g2 = 1'b1;
    n0 = n_detect;
    retrain();
    wait_st(RIVET_LTSSM_RECOVERY_SPEED, 30000, "Recovery.Speed from a lost 5.0 GT/s link");
    if ((lock_cycles < 2 * T_LOCK) || (lock_cycles > 2 * T_LOCK + 10))
      fail($sformatf("RcvrLock timeout at 5.0 GT/s: %0d PCLK, expected %0d", lock_cycles, 2 * T_LOCK));
    wait_st(RIVET_LTSSM_L0, 30000, "L0 from a lost 5.0 GT/s link");
    if (rate != RIVET_PIPE_RATE_GEN1) fail("L0 at the wrong rate from a lost 5.0 GT/s link");
    if (n_detect != n0) fail("went through Detect from a lost 5.0 GT/s link");
    $display("ok:   5.0 GT/s link lost");

    // 3. Not heard at 2.5 GT/s either.
    mute_g1 = 1'b1;
    retrain();
    wait_st(RIVET_LTSSM_DETECT_QUIET, 30000, "Detect with a silent partner");
    if ((lock_cycles < T_LOCK) || (lock_cycles > T_LOCK + 10))
      fail($sformatf("RcvrLock timeout at 2.5 GT/s: %0d PCLK, expected %0d", lock_cycles, T_LOCK));
    $display("ok:   silent partner");

    // 4. Hot Reset at 5.0 GT/s.
    mute_g1 = 1'b0;
    mute_g2 = 1'b0;
    spd_bit = 1'b1;
    to_gen2();
    hot_reset = 1'b1;
    spd_bit   = 1'b0;
    retrain();
    wait_st(RIVET_LTSSM_HOT_RESET, 5000, "Hot Reset");
    n0 = 0;
    while (st == RIVET_LTSSM_HOT_RESET) begin
      @(negedge clk);
      n0++;
    end
    if (n0 < 2 * T_HOT) fail($sformatf("Hot Reset lasted %0d PCLK, expected at least %0d", n0, 2 * T_HOT));
    hot_reset = 1'b0;
    wait_st(RIVET_LTSSM_DETECT_ACTIVE, 10000, "Detect.Active after Hot Reset");
    if (rate != RIVET_PIPE_RATE_GEN1) fail("Detect.Active at 5.0 GT/s");
    if (dq_cycles < T_1MS) fail($sformatf("Detect.Quiet lasted %0d PCLK, expected at least %0d", dq_cycles, T_1MS));
    wait_st(RIVET_LTSSM_L0, 60000, "L0 after Hot Reset");
    $display("ok:   Hot Reset at 5.0 GT/s");

    // 6. A Gen2 port and a Gen3 partner.
    @(negedge clk) rst_n = 1'b0;
    adv = 7'h0E;
    spd_bit = 1'b1;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    to_gen2();
    $display("ok:   Gen3 partner");

    // 7. Low-power states, on the 5.0 GT/s link.
    n0 = n_detect;
    for (int fast = 0; fast < 2; fast++) begin
      @(negedge clk) pm_l1 = 1'b1;
      wait_st(RIVET_LTSSM_L1_IDLE, 2000, "L1");
      rx_ei = 1'b1;
      pm_l1 = 1'b0;
      repeat ((fast != 0) ? 2 : 200) @(negedge clk);
      if (powerdown != RIVET_PIPE_P1) fail("not in P1 in L1");
      rx_ei = 1'b0;
      wait_st(RIVET_LTSSM_L0, 20000, "L0 after L1");
      repeat (50) @(negedge clk);
    end
    if (n_detect != n0) fail("went through Detect after L1");
    $display("ok:   L1 and back");
    for (int fast = 0; fast < 2; fast++) begin
      @(negedge clk) l0s = 1'b1;
      n0 = 0;
      while ((powerdown != RIVET_PIPE_P0S) && (n0 < 2000)) begin
        @(negedge clk);
        n0++;
      end
      if (powerdown != RIVET_PIPE_P0S) fail("not in P0s in L0s");
      repeat ((fast != 0) ? 2 : 200) @(negedge clk);
      l0s = 1'b0;
      wait_st(RIVET_LTSSM_L0, 20000, "L0 after L0s");
      repeat (50) @(negedge clk);
    end
    $display("ok:   L0s and back");

    // 8. A PHY that does not report power state changes.
    @(negedge clk) rst_n = 1'b0;
    adv     = 7'h06;
    pd_mute = 1'b1;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    to_gen2();
    @(negedge clk) pm_l1 = 1'b1;
    wait_st(RIVET_LTSSM_L1_IDLE, 2000, "L1 with a silent PHY");
    rx_ei = 1'b1;
    pm_l1 = 1'b0;
    repeat (200) @(negedge clk);
    rx_ei = 1'b0;
    wait_st(RIVET_LTSSM_L0, 20000, "L0 after L1 with a silent PHY");
    $display("ok:   PHY without power state reports");

    repeat (50) @(negedge clk);
    if (errors != 0) $fatal(1, "FAIL: rivet_ltssm_rate_tb (%0d errors)", errors);
    $display("PASS: rivet_ltssm_rate_tb");
    $finish;
  end
endmodule : rivet_ltssm_rate_tb

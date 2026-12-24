// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Link equalization at 8.0 GT/s (4.2.3, 4.2.6.4.2): rivet_ltssm and rivet_mac_eq
// against the partner and the PHY of rivet_eq_model_pkg, one TS1 at a time.
//   1. Symbols 6 to 9 equal the ones AMD's Endpoint sends for the same preset.
//   2. All phases, with requests for presets and coefficients, legal and not.
//   3. A Downstream partner that leaves out phases 2 and 3 (Upstream DUT).
//   4. Lane reversal: every PHY Lane gets the setting of its logical Lane.
//   5. A second change to 8.0 GT/s: no equalization, unless the partner sent
//      EQ TS2s again.
//   6. A partner that stops answering in any phase, or a link that fails later
//      in Recovery.RcvrLock, or a PHY that never ends its adaptation: back to 2.5 GT/s and L0, not Detect, and the
//      timeouts have the length of the standard.
//
// MODE 0 is an Upstream Port (Endpoint), MODE 1 a Downstream Port (Root Port).

`timescale 1ns/1ps

module rivet_mac_eq_tb #(
  parameter int unsigned MODE  = 0,
  parameter int unsigned LANES = 4
);
  import rivet_pkg::*;
  import rivet_eq_model_pkg::*;

  localparam bit DSP = (MODE == RIVET_MODE_RC);
  localparam int unsigned T_EQ = 1000;    // 4 ms
  localparam int unsigned T_LOCK = 1500;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #2 clk = ~clk;

  rivet_ltssm_state_e st;
  logic [2:0]         rate;
  logic [1:0]         powerdown;
  logic               txdetectrx, link_up, os_clr, cap_clr;
  logic [LANES-1:0]   lane_en;
  logic [11:0]        os_cnt;
  logic [1:0]         os_div;
  logic [LANES-1:0]   phystatus = '0, rx_detected = '0;

  // Test knobs
  logic       rx_err = 1'b0;
  logic       spd_bit = 1'b1;
  logic       eq_ts2 = 1'b1;
  logic       reverse = 1'b0;
  logic       mute_lock = 1'b0;       // nothing heard in Recovery.RcvrLock at 8.0 GT/s
  logic       phy_dead = 1'b0;        // receiver adaptation never ends
  int         mute_ph = -1;           // the partner stops at this phase
  logic [4*LANES-1:0] ts2_preset = '0;

  wire block = (rate == RIVET_PIPE_RATE_GEN3);
  rivet_eq_partner pa;
  int   errors = 0;
  logic eq_over = 1'b0;               // the partner has left equalization

  wire in_eq    = st inside {RIVET_LTSSM_RCVRY_EQ0, RIVET_LTSSM_RCVRY_EQ1, RIVET_LTSSM_RCVRY_EQ2,
                             RIVET_LTSSM_RCVRY_EQ3};
  wire in_lock  = (st == RIVET_LTSSM_RECOVERY_RCVRLOCK);
  wire in_rcfg  = (st == RIVET_LTSSM_RECOVERY_RCVRCFG);
  wire heard    = !block || (eq_over && !mute_lock);
  wire in_idle  = (st == RIVET_LTSSM_CFG_IDLE) || (st == RIVET_LTSSM_RECOVERY_IDLE);
  wire in_link  = (st == RIVET_LTSSM_CFG_LINKWIDTH_START) || (st == RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT);
  wire in_lane  = (st == RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT) || (st == RIVET_LTSSM_CFG_LANENUM_WAIT) ||
                  (st == RIVET_LTSSM_CFG_LANENUM_ACCEPT);
  wire in_cmpl  = (st == RIVET_LTSSM_CFG_COMPLETE);

  logic [8*LANES-1:0] lane_nums;
  always_comb for (int l = 0; l < LANES; l++) lane_nums[8*l +: 8] = 8'(l);

  logic [3:0] ec_all;
  logic       eq_ready, eq_done, eq_apply;

  rivet_ltssm #(
    .MODE (MODE), .GEN (3), .SPEED_CHANGE_EN (1'b1), .LANES (LANES),
    .T_DETECT_QUIET_CYC (5000), .T_DETECT_RETRY_CYC (5000), .T_DETECT_RATE_CYC (700),
    .T_POLL_ACTIVE_CYC (5000), .T_POLL_CFG_CYC (5000), .T_CONFIG_CYC (5000),
    .T_CFG_COMPLETE_CYC (5000), .T_CFG_IDLE_CYC (5000),
    .T_RCVRLOCK_CYC (T_LOCK), .T_SPEED_CYC (3000), .T_EQ_4MS_CYC (T_EQ),
    .T_HOT_RESET_CYC (1000), .T_DISABLED_CYC (1000), .N_TS1_POLLING (16)
  ) u_ltssm (
    .pclk_i (clk), .rst_ni (rst_n),
    .phystatus_i (phystatus), .rx_detected_i (rx_detected),
    .rxelecidle_i ('0), .rxvalid_i ('1),
    .ts1_pad_all_i (st == RIVET_LTSSM_POLLING_ACTIVE), .ts1_pad_any_i (st == RIVET_LTSSM_POLLING_ACTIVE),
    .ts2_pad_all_i (st == RIVET_LTSSM_POLLING_CONFIGURATION),
    .ts2_pad_any_i (st == RIVET_LTSSM_POLLING_CONFIGURATION),
    .ts1_link_all_i (in_link), .ts1_link_any_i (in_link),
    .ts1_lane_all_i (heard && (in_lane || in_lock)), .ts1_lane_any_i (heard && (in_lane || in_lock)),
    .ts2_cfg_all_i (heard && (in_cmpl || in_rcfg)), .ts2_cfg_any_i (heard && (in_cmpl || in_rcfg)),
    .ts_lock_all_i (heard && (in_lock || in_rcfg)),
    .idle_all_i (in_idle), .idle_any_i (in_idle), .idle_sym_any_i (in_idle),
    .ts_rx_any_i (1'b0),
    .ts1_link_lanes_i ('1), .ts1_lane_lanes_i ('1),
    .rx_link_num_i (8'h00), .rx_lane_num_i (lane_nums),
    .rx_rate_id_i ({spd_bit && !block && (in_lock || in_rcfg), 7'h0E}),
    .rx_train_ctrl_i (8'h00), .rx_n_fts_i (8'h20),
    .polarity_inverted_i ('0), .deskew_done_i (1'b1), .rx_err_i (rx_err), .nak_storm_i (1'b0),
    .aspm_l0s_req_i (1'b0), .aspm_l1_req_i (1'b0),
    .hot_reset_req_i (1'b0), .link_disable_req_i (1'b0),
    .eq_ec_i (ec_all), .eq_ready_i (eq_ready), .eq_done_i (eq_done), .eq_ts2_i (eq_ts2),
    .eq_apply_o (eq_apply),
    .os_cnt_clr_o (os_clr), .os_sent_cnt_i (os_cnt), .capture_clr_o (cap_clr), .lane_en_o (lane_en),
    .txdetectrx_o (txdetectrx), .powerdown_o (powerdown), .rate_o (rate),
    .ltssm_state_o (st), .link_up_o (link_up)
  );

  logic [LANES-1:0]      ts1_v = '0;
  logic [32*LANES-1:0]   ts1_eq = '0, tx_eq;
  logic [LANES-1:0][4:0] map_phys;
  logic [2*LANES-1:0]    txc, rxc;
  logic [4*LANES-1:0]    txp, rxp;
  logic [6*LANES-1:0]    txk;
  logic [5:0]            fs, lf;
  logic [18*LANES-1:0]   newk;
  logic [LANES-1:0]      txd, rxd;
  int                    phy_errors;

  always_comb for (int l = 0; l < LANES; l++) map_phys[l] = 5'(reverse ? LANES - 1 - l : l);

  // rivet_mac_os_rx clears its detection stage when the LTSSM changes state, so
  // it shows no TS1 in the first cycle of a state.
  logic cap_clr_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) cap_clr_q <= 1'b0;
    else        cap_clr_q <= cap_clr;

  rivet_mac_eq #(.MODE (MODE), .LANES (LANES)) u_eq (
    .pclk_i (clk), .rst_ni (rst_n), .state_i (st), .clr_i (cap_clr), .lane_en_i (lane_en),
    .apply_i (eq_apply), .ready_o (eq_ready), .ec_all_o (ec_all), .done_o (eq_done),
    .rx_ts1_i (cap_clr_q ? '0 : ts1_v), .rx_break_i ('0), .rx_eq_i (ts1_eq),
    .preset_vld_i ({LANES{eq_ts2}}), .preset_i (ts2_preset), .tx_eq_o (tx_eq),
    .map_phys_i (map_phys),
    .pipe_txeq_ctrl_o (txc), .pipe_txeq_preset_o (txp), .pipe_txeq_coeff_o (txk),
    .pipe_txeq_fs_i (fs), .pipe_txeq_lf_i (lf), .pipe_txeq_new_coeff_i (newk), .pipe_txeq_done_i (txd),
    .pipe_rxeq_ctrl_o (rxc), .pipe_rxeq_txpreset_o (rxp), .pipe_rxeq_done_i (rxd & {LANES{!phy_dead}}));

  rivet_phy_eq_model #(.LANES (LANES)) u_phy (
    .clk (clk), .rst_n (rst_n), .txeq_ctrl (txc), .txeq_preset (txp), .txeq_coeff (txk),
    .txeq_fs (fs), .txeq_lf (lf), .txeq_new_coeff (newk), .txeq_done (txd),
    .rxeq_ctrl (rxc), .rxeq_done (rxd), .errors (phy_errors));

  // One ordered set every 4 PCLK.
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n || os_clr) begin
      os_cnt <= '0;
      os_div <= '0;
    end else begin
      os_div <= os_div + 2'd1;
      if ((os_div == 2'd3) && (os_cnt != 12'hFFF)) os_cnt <= os_cnt + 12'd1;
    end

  // PHY: PhyStatus 20 PCLK after a detection, a rate or a power state change.
  int         phy_busy = 0;
  logic       phy_det = 1'b0, det_q = 1'b0;
  logic [2:0] rate_q = '0;
  logic [1:0] pd_q = 2'b10;
  always @(posedge clk) begin
    phystatus   <= '0;
    rx_detected <= '0;
    if (phy_busy != 0) begin
      phy_busy <= phy_busy - 1;
      if (phy_busy == 1) begin
        phystatus   <= '1;
        rx_detected <= {LANES{phy_det}};
      end
    end
    if (rst_n && ((rate != rate_q) || (powerdown != pd_q) || (txdetectrx && !det_q))) begin
      phy_busy <= 20;
      phy_det  <= txdetectrx && !det_q;
    end
    rate_q <= rate;
    pd_q   <= powerdown;
    det_q  <= txdetectrx;
  end

  // The partner hears a TS1 and sends one every 4 PCLK at 8.0 GT/s.
  int   div = 0;
  int   n_eq = 0, n_detect = 0, cyc = 0, last_cyc = 0;
  logic need_eq = 1'b1;
  logic early = 1'b0;                 // TS1s before the PHY had the preset
  rivet_ltssm_state_e st_q = RIVET_LTSSM_DETECT_QUIET, last_st = RIVET_LTSSM_DETECT_QUIET;

  task automatic fail(input string what);
    errors++;
    $display("FAIL: %0t: %s (state %s, rate %0d)", $time, what, st.name(), rate);
  endtask

  always @(negedge clk) begin
    ts1_v = '0;
    div   = (div + 1) % 4;
    if (!block) begin
      pa.reset();
      eq_over = 1'b0;
    end else if ((div == 0) && (in_eq || in_lock)) begin
      if (!need_eq) eq_over = 1'b1;
      else begin
        for (int l = 0; l < LANES; l++) pa.rx_ts1(l, tx_eq[32*l +: 32]);
        eq_over = pa.done();
      end
      if ((mute_ph < 0) || (pa.ph != mute_ph)) begin
        ts1_v = '1;
        for (int l = 0; l < LANES; l++) ts1_eq[32*l +: 32] = pa.tx(l);
      end
    end
    if (in_eq && (st_q == RIVET_LTSSM_RECOVERY_SPEED)) begin
      n_eq++;
      if (!eq_ready) early = 1'b1;
    end
    if ((st == RIVET_LTSSM_DETECT_QUIET) && (st_q != st)) n_detect++;
    if (st != st_q) begin last_cyc = cyc; last_st = st_q; cyc = 0; end
    cyc++;
    st_q = st;
  end

  task automatic wait_st(input rivet_ltssm_state_e want, input int max, input string what);
    int n = 0;
    while ((st != want) && (n < max)) begin @(negedge clk); n++; end
    if (st != want) fail({"never reached ", what});
  endtask

  task automatic retrain();
    @(negedge clk) rx_err = 1'b1;
    @(negedge clk);
    @(negedge clk) rx_err = 1'b0;
  endtask

  task automatic restart();
    @(negedge clk) rst_n = 1'b0;
    repeat (30) @(negedge clk);
    rst_n = 1'b1;
    wait_st(RIVET_LTSSM_L0, 60000, "L0");
    if (rate != RIVET_PIPE_RATE_GEN1) fail("first L0 not at 2.5 GT/s");
  endtask

  // The setting every PHY Lane ends up with
  task automatic check_phy(input int p, input string what);
    for (int l = 0; l < LANES; l++)
      if (u_phy.k[l] != eq_preset(p)) fail($sformatf("%s: PHY lane %0d has %p", what, l, u_phy.k[l]));
  endtask

  task automatic to_gen3(input string what);
    retrain();
    wait_st(RIVET_LTSSM_RECOVERY_SPEED, 5000, "Recovery.Speed");
    wait_st(RIVET_LTSSM_L0, 60000, "L0 at 8.0 GT/s");
    if (rate != RIVET_PIPE_RATE_GEN3) fail({what, ": not at 8.0 GT/s"});
    if (pa.errors != 0) fail({what, ": ", pa.msg});
  endtask

  function automatic eq_req_t rq_p(input int p);
    return '{use_p: 1'b1, p: 4'(p), k: '0};
  endfunction
  function automatic eq_req_t rq_k(input int pre, input int main, input int post);
    return '{use_p: 1'b0, p: 4'd0, k: '{post: 6'(post), main: 6'(main), pre: 6'(pre)}};
  endfunction

  int n0, d0, want;

  initial begin
    pa = new();
    pa.lanes    = LANES;
    pa.upstream = DSP;
    pa.reset();

    // 1. Recorded from AMD's Endpoint with preset 4, phases 0 and 1.
    if ((eq_syms(2'd0, 1'b0, 4'd4, eq_preset(4)) != 32'h80280020) || (eq_syms_ph1(4'd4) != 32'h000C2821))
      fail("the model does not match the recorded TS1s");

    // 2. All phases. The Root Port gets no EQ TS2s and starts with preset 4.
    ts2_preset = {LANES{4'd7}};
    eq_ts2     = !DSP;
    pa.dut_p   = DSP ? 4 : 7;
    pa.reqs    = '{rq_p(5), rq_k(4, 30, 6), rq_k(11, 25, 4), rq_k(4, 30, 7), rq_k(5, 22, 13),
                   rq_k(10, 30, 0), rq_p(12), rq_p(8)};
    restart();
    to_gen3("all phases");
    if (pa.n_ok != 8) fail($sformatf("%0d of 8 requests answered", pa.n_ok));
    if (!pa.full) fail("phases 2 and 3 left out");
    if (early) fail("TS1s before the PHY had its preset");
    if (n_eq != 1) fail("equalization did not run once");
    check_phy(8, "after the last request");
    for (int l = 0; l < LANES; l++)
      if (tx_eq[32*l +: 32] != eq_syms(2'd0, 1'b0, 4'd8, eq_preset(8)))
        fail($sformatf("fields after equalization %h", tx_eq[32*l +: 32]));
    $display("ok:   all phases, 8 requests");

    // 3. Phases 2 and 3 left out, by a partner that is the Root Port.
    if (!DSP) begin
      pa.reqs   = {};
      pa.skip23 = 1'b1;
      restart();
      to_gen3("phases 0 and 1");
      if (pa.full) fail("phases 2 and 3 not left out");
      check_phy(7, "after phase 1");
      pa.skip23 = 1'b0;
      $display("ok:   phases 0 and 1 only");

      // A reserved preset in the EQ TS2s
      ts2_preset = {LANES{4'd13}};
      pa.dut_p   = 4;
      restart();
      to_gen3("reserved preset");
      check_phy(4, "reserved preset");
      ts2_preset = {LANES{4'd7}};
      pa.dut_p   = 7;
      $display("ok:   reserved preset");
    end

    // 4. Lane reversal: a different preset on every Lane, straight to the PHY.
    if (!DSP && (LANES > 1)) begin
      pa.lanes = 0;                   // it has one preset for all Lanes: no checks
      reverse  = 1'b1;
      for (int l = 0; l < LANES; l++) ts2_preset[4*l +: 4] = 4'(l + 5);
      restart();
      retrain();
      wait_st(RIVET_LTSSM_RCVRY_EQ0, 5000, "phase 0");
      @(negedge clk);
      for (int l = 0; l < LANES; l++) begin
        if (u_phy.k[LANES-1-l] != eq_preset(l + 5)) fail($sformatf("reversed: logical lane %0d", l));
        if (tx_eq[32*l +: 32] != eq_syms(2'd0, 1'b0, 4'(l + 5), eq_preset(l + 5)))
          fail($sformatf("reversed: fields of logical lane %0d", l));
      end
      reverse    = 1'b0;
      ts2_preset = {LANES{4'd7}};
      pa.lanes   = LANES;
      pa.errors  = 0;
      $display("ok:   lane reversal");
    end

    // 5. and 6.
    pa.reqs = '{rq_p(6)};
    restart();
    to_gen3("before the failures");
    d0      = n_detect;
    n0      = n_eq;
    // The link stops working in Recovery.RcvrLock at 8.0 GT/s.
    mute_lock = 1'b1;
    spd_bit   = 1'b0;
    need_eq   = 1'b0;
    retrain();
    wait_st(RIVET_LTSSM_RECOVERY_SPEED, 5000, "Recovery.Speed from a lost 8.0 GT/s link");
    wait_st(RIVET_LTSSM_L0, 20000, "L0 from a lost 8.0 GT/s link");
    if (rate != RIVET_PIPE_RATE_GEN1) fail("lost link: not at 2.5 GT/s");
    // Back up with standard TS2s: no second equalization.
    mute_lock = 1'b0;
    spd_bit   = 1'b1;
    eq_ts2    = 1'b0;
    to_gen3("second change");
    if (n_eq != n0) fail("equalized again without EQ TS2s");
    if (n_detect != d0) fail("lost link: went through Detect");
    $display("ok:   lost link, second change without equalization");
    if (!DSP) begin
      // And with EQ TS2s: equalization again.
      mute_lock = 1'b1;
      spd_bit   = 1'b0;
      retrain();
      wait_st(RIVET_LTSSM_RECOVERY_SPEED, 5000, "Recovery.Speed from a lost 8.0 GT/s link");
      wait_st(RIVET_LTSSM_L0, 20000, "L0 from a lost 8.0 GT/s link");
      mute_lock = 1'b0;
      spd_bit   = 1'b1;
      eq_ts2    = 1'b1;
      need_eq   = 1'b1;
      to_gen3("third change");
      if (n_eq != n0 + 1) fail("no equalization after EQ TS2s");
      $display("ok:   equalization again after EQ TS2s");
    end
    need_eq = 1'b1;
    eq_ts2  = !DSP;

    // The partner stops in one phase after another; last, the PHY does.
    for (int p = 1; p < 5; p++) begin
      automatic rivet_ltssm_state_e at;
      mute_ph  = (p < 4) ? p : -1;
      phy_dead = (p == 4);
      restart();
      d0 = n_detect;
      retrain();
      wait_st(RIVET_LTSSM_RECOVERY_SPEED, 5000, "Recovery.Speed");
      while (st == RIVET_LTSSM_RECOVERY_SPEED) @(negedge clk);
      wait_st(RIVET_LTSSM_RECOVERY_SPEED, 40000, "Recovery.Speed after a phase timeout");
      repeat (2) @(negedge clk);
      at = last_st;
      case (at)
        RIVET_LTSSM_RCVRY_EQ0: want = 3 * T_EQ;
        RIVET_LTSSM_RCVRY_EQ1: want = DSP ? 6 * T_EQ : 3 * T_EQ;
        RIVET_LTSSM_RCVRY_EQ2: want = DSP ? 8 * T_EQ : 6 * T_EQ;
        RIVET_LTSSM_RCVRY_EQ3: want = DSP ? 6 * T_EQ : 8 * T_EQ;
        default: begin want = 0; fail("not a phase timeout"); end
      endcase
      n0 = last_cyc;
      if ((last_cyc < want) || (last_cyc > want + 10))
        fail($sformatf("%s lasted %0d, expected %0d", at.name(), last_cyc, want));
      wait_st(RIVET_LTSSM_L0, 20000, "L0 after a phase timeout");
      if (rate != RIVET_PIPE_RATE_GEN1) fail("phase timeout: not at 2.5 GT/s");
      if (n_detect != d0) fail("phase timeout: went through Detect");
      if (!link_up) fail("phase timeout: link down");
      repeat (300) @(negedge clk);
      if (st != RIVET_LTSSM_L0) fail("phase timeout: did not stay in L0");
      if ((p == 4) && (at != (DSP ? RIVET_LTSSM_RCVRY_EQ3 : RIVET_LTSSM_RCVRY_EQ2)))
        fail("PHY silent: timeout in the wrong phase");
      $display("ok:   %s, timeout in %s after %0d",
               (p == 4) ? "PHY silent" : $sformatf("partner silent in phase %0d", p), at.name(), n0);
    end

    if (pa.errors != 0) fail(pa.msg);
    if (phy_errors != 0) fail($sformatf("%0d PHY command errors", phy_errors));
    if (errors != 0) $fatal(1, "FAIL: rivet_mac_eq_tb MODE=%0d LANES=%0d (%0d errors)", MODE, LANES, errors);
    $display("PASS: rivet_mac_eq_tb MODE=%0d LANES=%0d", MODE, LANES);
    $finish;
  end
endmodule : rivet_mac_eq_tb

// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Gen2 LTSSM: Detect -> Polling -> Configuration -> L0.
// Encodings: rivet_pkg::rivet_ltssm_state_e (PG213 cfg_ltssm_state).
//
// MODE=EP/USP: Upstream Port Config (adopt Link# / Lane# from Downstream).
// MODE=RC/DSP: Downstream Port Config (offer Link# then assign Lane#).
//
// The link always trains at 2.5 GT/s regardless of GEN; 5.0 GT/s is reached
// only by entering Recovery.Speed from Recovery.RcvrCfg when both sides set
// the Data Rate Identifier speed-change bit (Base 2.1 §4.2.6.2.4).
// Gen2 capability is advertised in TS Symbol 4 throughout training.
//
// Timeouts are parameters so simulation can shrink 12/24/48/2 ms to a few
// hundred cycles without touching the RTL. They count PCLK cycles at 2.5 GT/s;
// Recovery, Hot Reset and Disabled double them at higher rates (faster PCLK).

module rivet_ltssm #(
  parameter int unsigned MODE  = 0,
  parameter int unsigned GEN   = 2,
  // When 0: advertise Gen1 rate ID and never request Speed Change (PG213 BFM).
  parameter bit          SPEED_CHANGE_EN = 1'b1,
  parameter int unsigned LANES = 1,

  parameter int unsigned T_DETECT_QUIET_CYC = rivet_pkg::RIVET_T_12MS_CYC,
  parameter int unsigned T_DETECT_RETRY_CYC = rivet_pkg::RIVET_T_12MS_CYC,
  // Least stay in Detect.Quiet when the PHY has to return to 2.5 GT/s
  // (4.2.6.1.1) or go from P0 to P1.
  parameter int unsigned T_DETECT_RATE_CYC  = rivet_pkg::RIVET_T_1MS_CYC,
  parameter int unsigned T_POLL_ACTIVE_CYC  = rivet_pkg::RIVET_T_24MS_CYC,
  parameter int unsigned T_POLL_CFG_CYC     = rivet_pkg::RIVET_T_48MS_CYC,
  parameter int unsigned T_CONFIG_CYC       = rivet_pkg::RIVET_T_24MS_CYC,
  parameter int unsigned T_CFG_COMPLETE_CYC = rivet_pkg::RIVET_T_2MS_CYC,
  parameter int unsigned T_CFG_IDLE_CYC     = rivet_pkg::RIVET_T_2MS_CYC,
  parameter int unsigned T_RCVRLOCK_CYC     = rivet_pkg::RIVET_T_24MS_CYC,
  parameter int unsigned T_SPEED_CYC        = rivet_pkg::RIVET_T_24MS_CYC,
  // 4 ms at 250 MHz. The equalization phases last 12, 24 or 32 ms (4.2.6.4.2).
  parameter int unsigned T_EQ_4MS_CYC       = 4 * rivet_pkg::RIVET_T_2MS_CYC,
  parameter int unsigned T_HOT_RESET_CYC    = rivet_pkg::RIVET_T_2MS_CYC,
  parameter int unsigned T_DISABLED_CYC     = rivet_pkg::RIVET_T_2MS_CYC,
  parameter int unsigned N_TS1_POLLING      = rivet_pkg::RIVET_N_TS1_POLLING,
  parameter logic [7:0]  N_FTS_ADV          = 8'hFF
) (
  input  logic pclk_i,
  input  logic rst_ni,

  // PHY status, fanned out of the PIPE adapter
  input  logic [LANES-1:0] phystatus_i,
  input  logic [LANES-1:0] rx_detected_i,
  input  logic [LANES-1:0] rxelecidle_i,
  input  logic [LANES-1:0] rxvalid_i,

  // Ordered-set reception (rivet_mac_os_rx)
  input  logic             ts1_pad_all_i,
  input  logic             ts1_pad_any_i,
  input  logic             ts2_pad_all_i,
  input  logic             ts2_pad_any_i,
  input  logic             ts1_link_all_i,
  input  logic             ts1_link_any_i,
  input  logic             ts1_lane_all_i,
  input  logic             ts1_lane_any_i,
  input  logic             ts2_cfg_all_i,
  // Every configured lane: eight consecutive TS1 or TS2 with Link and Lane
  // numbers (Recovery.RcvrLock exit, 4.2.6.4.1).
  input  logic             ts_lock_all_i = 1'b0,
  input  logic             ts2_cfg_any_i,
  input  logic             idle_all_i,
  input  logic             idle_any_i,
  input  logic             idle_sym_any_i, // one descrambled Idle Symbol (not 8-consec)
  input  logic             ts_rx_any_i,    // one whole TS1 or TS2 on any enabled Lane
  input  logic [LANES-1:0] ts1_link_lanes_i,
  input  logic [LANES-1:0] ts1_lane_lanes_i,
  input  logic [7:0]       rx_link_num_i,
  input  logic [8*LANES-1:0] rx_lane_num_i,
  input  logic [7:0]       rx_rate_id_i,
  input  logic [7:0]       rx_train_ctrl_i,
  input  logic [7:0]       rx_n_fts_i,
  input  logic [LANES-1:0] polarity_inverted_i,
  input  logic             deskew_done_i,
  input  logic             rx_err_i,
  input  logic             nak_storm_i, // REPLAY_NUM exhausted → Recovery

  // Minimal ASPM requests (level): L0 → Tx_L0s / L1 while asserted.
  input  logic             aspm_l0s_req_i,
  input  logic             aspm_l1_req_i,
  // Link Control Extended Synch: N_TS1_POLLING (1024, as Polling.Active)
  // TS1s in Recovery.RcvrLock before RcvrCfg (4.2.6.4.1).
  input  logic             ext_synch_i = 1'b0,
  input  logic             tx_pkt_busy_i = 1'b0,  // the MAC is inside a packet
  output logic             tx_pkt_hold_o,           // L0 exit due: start no new packet
  input  logic             pm_enter_l1_i = 1'b0,   // PM handshake done: L1 (5.3.2.1)
  input  logic             pm_enter_l23_i = 1'b0,  // ... L2/L3 Ready (5.3.2.3)
  // Downstream only. Level requests; Upstream ignores them.
  input  logic             hot_reset_req_i,
  input  logic             link_disable_req_i,

  // Equalization fields and PHY commands (rivet_mac_eq)
  input  logic [3:0]       eq_ec_i = 4'b0000,      // every Lane received this EC twice in a row
  input  logic             eq_ready_i = 1'b1,      // the PHY has the starting preset
  input  logic             eq_done_i = 1'b0,       // nothing more to ask of the partner
  input  logic             eq_ts2_i = 1'b0,        // the partner's last TS2s were EQ TS2s
  output logic             eq_apply_o,             // pulse: starting preset to the PHY

  // Ordered-set transmission (rivet_mac_os_tx)
  output rivet_pkg::rivet_mac_os_type_e os_req_o,
  output logic                          os_req_valid_o,
  output logic                          os_cnt_clr_o,
  output logic [7:0]                    tx_link_num_o,
  output logic [8*LANES-1:0]            tx_lane_num_o,
  output logic                          tx_link_pad_o,
  output logic                          tx_lane_pad_o,
  output logic [7:0]                    tx_n_fts_o,
  output logic [7:0]                    tx_rate_id_o,
  output logic [7:0]                    tx_train_ctrl_o,
  input  logic [11:0]                   os_sent_cnt_i,
  output logic                          capture_clr_o,
  output logic [LANES-1:0]              lane_en_o,

  // PIPE command / assist (toward pipe adapter)
  output logic                    txdetectrx_o,
  output logic [LANES-1:0]        txelecidle_o,
  // Loopback slave, Loopback.Active: the MAC retransmits the received
  // symbols as they arrive (4.2.6.10.2).
  output logic                    loopback_o,
  output logic [LANES-1:0]        rxpolarity_o,
  output logic [1:0]              powerdown_o,
  output logic [2:0]              rate_o,
  output logic                    as_mac_in_detect_o,
  output logic                    as_cdr_hold_req_o,
  output logic                    as_mac_in_L0_o,

  // Status toward DLL / user
  output rivet_pkg::rivet_ltssm_state_e ltssm_state_o,
  output logic                          link_up_o,
  output logic [2:0]                    negotiated_width_o,
  output logic [1:0]                    negotiated_speed_o,
  output logic                          accept_dll_tlp_o,
  output logic [7:0]                    remote_rate_id_o,
  output logic [7:0]                    remote_n_fts_o,
  // Sticky until Detect: full reverse of enabled set (0..W-1 ↔ W-1..0).
  output logic                          lane_reversed_o
);

  import rivet_pkg::*;

  // Cycles to transmit one TS on a 16-bit per-lane PIPE datapath. Used only by
  // the elaboration checks below, which catch scaled-down simulation timeouts
  // that are too short to ever satisfy the "N sent" exit conditions.
  localparam int unsigned CYC_PER_TS = RIVET_TS_LEN / 2;

`ifndef SYNTHESIS
  initial begin
    if (!(MODE == RIVET_MODE_EP || MODE == RIVET_MODE_RC ||
          MODE == RIVET_MODE_USP || MODE == RIVET_MODE_DSP))
      $error("rivet_ltssm: MODE must be EP/RC/USP/DSP (got %0d)", MODE);
    if (!(GEN == RIVET_GEN1 || GEN == RIVET_GEN2 || GEN == RIVET_GEN3 ||
          GEN == RIVET_GEN4))
      $error("rivet_ltssm: GEN=1, 2, 3, or 4 only (got %0d)", GEN);
    if (!rivet_lanes_legal(LANES))
      $error("rivet_ltssm LANES must be 1, 2, or 4");
    if (N_TS1_POLLING > 4095)
      $error("rivet_ltssm: N_TS1_POLLING must fit the 12-bit TX counter");
    if (T_POLL_ACTIVE_CYC <= (N_TS1_POLLING * CYC_PER_TS))
      $error("rivet_ltssm: T_POLL_ACTIVE_CYC=%0d cannot fit %0d TS1 (%0d cycles)",
             T_POLL_ACTIVE_CYC, N_TS1_POLLING, N_TS1_POLLING * CYC_PER_TS);
    if (T_POLL_CFG_CYC <= (RIVET_N_TS_AFTER_RX * CYC_PER_TS))
      $error("rivet_ltssm: T_POLL_CFG_CYC=%0d cannot fit %0d TS2",
             T_POLL_CFG_CYC, RIVET_N_TS_AFTER_RX);
    if (T_CFG_COMPLETE_CYC <= (RIVET_N_TS_AFTER_RX * CYC_PER_TS))
      $error("rivet_ltssm: T_CFG_COMPLETE_CYC=%0d cannot fit %0d TS2",
             T_CFG_COMPLETE_CYC, RIVET_N_TS_AFTER_RX);
  end
`endif

  // Downstream Port offers Link# / Lane#; Upstream adopts them.
  localparam bit IS_DOWNSTREAM =
      (MODE == RIVET_MODE_RC) || (MODE == RIVET_MODE_DSP);

  // Fixed Link number offered by Downstream Port Config (single-link soft IP).
  localparam logic [7:0] DP_LINK_NUM = 8'h00;

  // Sequential Lane numbers 0..n-1 (also the Downstream assignment).
  logic [8*LANES-1:0] default_lane_num;
  always_comb begin
    default_lane_num = '0;
    for (int unsigned l = 0; l < LANES; l++) default_lane_num[8*l +: 8] = 8'(l);
  end

  rivet_ltssm_state_e state_q, state_d;

  logic [LANES-1:0] lane_en_q,     lane_en_d;
  logic [LANES-1:0] detect_map_q,  detect_map_d;
  logic [LANES-1:0] detect_seen_q, detect_seen_d;
  logic [LANES-1:0] detect_prev_q, detect_prev_d;
  logic             detect_pass_q, detect_pass_d;
  logic             detect_wait_q, detect_wait_d;
  logic [7:0]       link_num_q,    link_num_d;
  logic [8*LANES-1:0] lane_num_q,  lane_num_d;
  logic             link_pad_q,    link_pad_d;
  logic             lane_pad_q,    lane_pad_d;
  logic [LANES-1:0] rxpolarity_q,  rxpolarity_d;
  logic             rx_seen_q,     rx_seen_d;
  logic             link_up_q,     link_up_d;
  logic             idle_to_rlock_q, idle_to_rlock_d;
  logic             idle_rx_ok_q,  idle_rx_ok_d; // latched 8-consec Idle (CFG_IDLE)
  logic [7:0]       remote_rate_q, remote_rate_d;
  logic [7:0]       remote_nfts_q, remote_nfts_d;
  logic [2:0]       rate_q,        rate_d;
  logic             speed_ei_q,    speed_ei_d;   // Electrical Idle after EIOS
  logic             exit_eios_q,   exit_eios_d;  // Hot Reset done: EIOSs before Detect
  logic [LANES-1:0] phy_ack_q,     phy_ack_d;    // PhyStatus seen per lane
  logic             lane_rev_q,    lane_rev_d;   // full lane reversal sticky
  logic             speed_chg_done_q, speed_chg_done_d; // Speed executed this Recovery
  logic             spd_fail_q, spd_fail_d;  // no lock at 5.0 GT/s: Recovery.Speed to 2.5 GT/s
  logic             dq_hold_q, dq_hold_d;    // Detect.Quiet: 1 ms for the PHY to settle
  logic             dq_p0_q, dq_p0_d;        // ... stay in P0 until the PHY reports the change
  logic [LANES-1:0] dq_ack_q, dq_ack_d;      // ... PhyStatus seen per lane
  logic             wake_q, wake_d;          // leaving P1 or P0s, still in Electrical Idle
  logic             spd_same_q, spd_same_d;  // Recovery.Speed kept the rate: no PhyStatus
  logic             dis_rx_ei_q, dis_rx_ei_d;  // Disabled: the receiver went electrically idle
  logic             dis_ts_q, dis_ts_d;        // Disabled: the TS1s with Disable Link are sent
  logic [1:0]       lb_rx_q, lb_rx_d;          // TS1s in a row with the Loopback bit
  logic [2:0]       rate_l0_q;                  // rate of the last L0
  logic             eq_req_q, eq_req_d;         // Recovery.Speed leads to equalization
  logic             eq_ap_q,  eq_ap_d;          // ... and the starting preset is on its way
  logic [1:0]       eq_ok_q,  eq_ok_d;          // equalized since Detect: 8.0, 16.0 GT/s
  logic             l0s_exit_q,    l0s_exit_d;   // Tx_L0s exit (FTS) sub-phase
  logic             l23_q,         l23_d;        // L1_ENTRY leads to L2/L3 Ready
  logic             l1_rx_ei_q,    l1_rx_ei_d;   // L1/L2: the partner went idle too
  logic             l1_pm_q,       l1_pm_d;      // this L1 came from the PM handshake
  logic             rec_pend_q,    rec_pend_d;   // L0: Recovery due once the packet ends
  logic             tx_hot_reset_q, tx_hot_reset_d; // Downstream is sending Hot Reset
  logic             tx_disable_q,   tx_disable_d;   // Downstream is sending Disable Link
  logic             accept_dll_tlp_q;
  logic             in_detect_q;

  logic timer_expired;
  logic timer_load;
  logic [RIVET_LTSSM_TIMER_W-1:0] timer_limit;

  logic detect_done;
  logic detect_all;
  logic detect_none;
  logic lane_num_match;
  logic rxvalid_lost;
  logic state_change;

  assign detect_done = (detect_seen_q == {LANES{1'b1}});
  assign detect_all  = (detect_map_q  == {LANES{1'b1}});
  assign detect_none = (detect_map_q  == '0);

  // Enabled physical Lanes numbered 0..W-1 in ascending phys order.
  // Both loops are bounded by LANES. A trip count of w does not unroll in Vivado.
  function automatic logic lanes_num_forward(
      input logic [LANES-1:0]     en,
      input logic [8*LANES-1:0]   nums
  );
    int unsigned seen;
    logic        ok;
    seen = 0;
    ok   = 1'b1;
    for (int unsigned i = 0; i < LANES; i++) begin
      if (en[i]) begin
        if (nums[8*i +: 8] != 8'(seen))
          ok = 1'b0;
        seen++;
      end
    end
    return ok && (seen != 0);
  endfunction

  // Full reverse only: nums on enabled phys = W-1 .. 0 (×1 is never reverse).
  function automatic logic lanes_num_reverse(
      input logic [LANES-1:0]     en,
      input logic [8*LANES-1:0]   nums
  );
    int unsigned w;
    int unsigned seen;
    logic        ok;
    w = 0;
    for (int unsigned i = 0; i < LANES; i++)
      if (en[i]) w++;
    seen = 0;
    ok   = (w > 1);
    for (int unsigned i = 0; i < LANES; i++) begin
      if (en[i]) begin
        if (nums[8*i +: 8] != 8'(w - 1 - seen))
          ok = 1'b0;
        seen++;
      end
    end
    return ok;
  endfunction

  always_comb begin
    lane_num_match = 1'b1;
    for (int unsigned l = 0; l < LANES; l++) begin
      if (lane_en_q[l] && (rx_lane_num_i[8*l +: 8] != lane_num_q[8*l +: 8]))
        lane_num_match = 1'b0;
    end
  end

  assign rxvalid_lost = ((rxvalid_i & lane_en_q) != lane_en_q);

  // Desire a change from Gen1 when both advertise 5.0 GT/s or more.
  wire remote_gen2_ok = remote_rate_q[2];
  wire remote_gen3_ok = remote_rate_q[3];
  wire remote_gen4_ok = remote_rate_q[4];
  // One speed change per Recovery visit (speed_chg_done_q), so a peer that keeps
  // bit 7 set cannot bounce Gen1 → Gen2 → Gen1 within the same Recovery.
  // L0 clears speed_chg_done every cycle, including L0 at Gen3, so the next
  // Recovery can change speed. A Gen2 downshift never sits at rate Gen3.
  wire want_speed_chg = SPEED_CHANGE_EN && (GEN >= 2) && !speed_chg_done_q &&
                        (rate_q == RIVET_PIPE_RATE_GEN1) && remote_gen2_ok;
  // Gen1 or Gen2 → 8.0 GT/s, in one step, when GEN supports it and the partner
  // advertises bit 3. It wins over 5.0 GT/s in Recovery.Speed.
  wire want_gen3 = SPEED_CHANGE_EN && (GEN >= 3) && !speed_chg_done_q &&
                   !rivet_pipe_block_rate(rate_q) && remote_gen3_ok;
  // Gen3 → 16.0 GT/s when GEN supports it and the partner advertises bit 4.
  wire want_gen4 = SPEED_CHANGE_EN && (GEN >= 4) && !speed_chg_done_q &&
                   (rate_q == RIVET_PIPE_RATE_GEN3) && remote_gen4_ok;
  // At 5.0 GT/s this side asks for no change of its own: it follows a
  // partner that sets speed_change (4.2.6.4.1). Recovery.Speed then takes
  // the highest rate both advertise: 5.0 GT/s again, or 2.5 GT/s once the
  // partner advertises only that (4.2.6.4.3). A Gen3 advertisement wins.
  wire want_downshift = SPEED_CHANGE_EN && (GEN >= 2) && !speed_chg_done_q &&
                        (rate_q == RIVET_PIPE_RATE_GEN2) &&
                        rx_rate_id_i[RIVET_TS_RATE_SPEED_CHANGE_BIT] && !want_gen3;
  wire in_rec_ts = (state_q == RIVET_LTSSM_RECOVERY_RCVRLOCK) ||
                   (state_q == RIVET_LTSSM_RECOVERY_RCVRCFG);
  wire mutual_speed_chg = (want_speed_chg || want_downshift || want_gen3 ||
                           want_gen4) &&
                          rx_rate_id_i[RIVET_TS_RATE_SPEED_CHANGE_BIT];
  // FTS count when leaving Tx_L0s: partner's advertised N_FTS, at least 4.
  wire [11:0] l0s_fts_count = (remote_nfts_q < 8'd4) ? 12'd4 : {4'h0, remote_nfts_q};
  // TS2s to send before Recovery.Speed, counted from the first TS2 received.
  wire [11:0] n_ts2_speed = rivet_pkg::rivet_pipe_block_rate(rate_q)
                            ? 12'(RIVET_N_TS2_SPEED_128B) : 12'(RIVET_N_TS2_SPEED_8B);

  // Recovery.Speed (Base 4.2.6.4.2): Electrical Idle until the Receiver Lanes
  // are idle, then at least 800 ns more. Idle: RxElecIdle on every enabled
  // Lane, or no TS1/TS2 for 1280 UI (Table 4-11; 64 PCLK at two symbols a
  // PCLK, longer at wider PIPE). 400 PCLK is 800 ns at up to 500 MHz.
  localparam int unsigned T_SPEED_QUIET_CYC = 64;
  localparam int unsigned T_SPEED_EI_CYC    = 400;
  logic [6:0] spd_quiet_q;
  logic       spd_rx_ei_q;
  logic [8:0] spd_ei_cnt_q;
  wire spd_rx_ei_now = ((rxelecidle_i & lane_en_q) == lane_en_q) ||
                       (spd_quiet_q >= 7'(T_SPEED_QUIET_CYC));
  wire spd_ei_done   = spd_rx_ei_q && (spd_ei_cnt_q >= 9'(T_SPEED_EI_CYC));

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      spd_quiet_q  <= '0;
      spd_rx_ei_q  <= 1'b0;
      spd_ei_cnt_q <= '0;
    end else if ((state_q != RIVET_LTSSM_RECOVERY_SPEED) || !speed_ei_q) begin
      spd_quiet_q  <= '0;
      spd_rx_ei_q  <= 1'b0;
      spd_ei_cnt_q <= '0;
    end else begin
      if (ts_rx_any_i)               spd_quiet_q <= '0;
      else if (spd_quiet_q != 7'h7F) spd_quiet_q <= spd_quiet_q + 7'd1;
      if (spd_rx_ei_now)             spd_rx_ei_q <= 1'b1;
      if (spd_rx_ei_q && !spd_ei_done) spd_ei_cnt_q <= spd_ei_cnt_q + 9'd1;
    end
  end

  // Out of P1 or P0s: let PhyStatus of the operation before it pass, ask for
  // P0, and stay in Electrical Idle until the PHY reports P0 with PhyStatus.
  // T_WAKE_QUIET_CYC clocks without PhyStatus also cover the registers between
  // here and the PIPE pins. A PHY that reports nothing costs 1 ms.
  localparam int unsigned T_WAKE_QUIET_CYC = 8;
  logic [2:0]       wake_cnt_q;
  logic             wake_p0_q;               // P0 requested
  logic [LANES-1:0] wake_ack_q;              // PhyStatus seen per lane since
  wire wake_done    = wake_p0_q &&
                      (((wake_ack_q & lane_en_q) == lane_en_q) || timer_expired);
  // The PHY has reported the low-power state itself (L1, L0s).
  wire low_pwr_done = ((phy_ack_q & lane_en_q) == lane_en_q) || timer_expired;

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wake_cnt_q <= '0;
      wake_p0_q  <= 1'b0;
      wake_ack_q <= '0;
    end else if (!wake_q) begin
      wake_cnt_q <= '0;
      wake_p0_q  <= 1'b0;
      wake_ack_q <= '0;
    end else if (!wake_p0_q) begin
      wake_cnt_q <= (phystatus_i != '0) ? 3'd0 : (wake_cnt_q + 3'd1);
      wake_p0_q  <= timer_expired ||
                    ((phystatus_i == '0) && (wake_cnt_q == 3'(T_WAKE_QUIET_CYC - 1)));
    end else begin
      wake_ack_q <= wake_ack_q | phystatus_i;
    end
  end

  wire saw_any_ts = ts1_pad_any_i || ts2_pad_any_i || ts1_link_any_i ||
                    ts1_lane_any_i || ts2_cfg_any_i;
  wire rx_hot_reset = saw_any_ts && rx_train_ctrl_i[RIVET_TS_TC_HOT_RESET];
  wire rx_disable   = saw_any_ts && rx_train_ctrl_i[RIVET_TS_TC_DISABLE];
  wire ts1_any      = ts1_pad_any_i || ts1_link_any_i || ts1_lane_any_i;

  // Ordered set a state asks for. os_req_c in the state machine is the
  // reference; this repeats it from the next state, so the request reaches
  // rivet_mac_os_tx from registers in the same cycle. A Downstream Port in
  // Disabled also looks at link_disable_req_i and keeps the decode.
  function automatic rivet_mac_os_type_e os_req_of(input rivet_ltssm_state_e st,
                                                   input logic speed_ei,
                                                   input logic l0s_exit,
                                                   input logic exit_eios,
                                                   input logic dis_ts);
    unique case (st)
      RIVET_LTSSM_POLLING_ACTIVE,
      RIVET_LTSSM_CFG_LINKWIDTH_START,
      RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT,
      RIVET_LTSSM_CFG_LANENUM_WAIT,
      RIVET_LTSSM_CFG_LANENUM_ACCEPT,
      RIVET_LTSSM_RECOVERY_RCVRLOCK,
      RIVET_LTSSM_RCVRY_EQ0,
      RIVET_LTSSM_RCVRY_EQ1,
      RIVET_LTSSM_RCVRY_EQ2,
      RIVET_LTSSM_RCVRY_EQ3:       return RIVET_MAC_OS_TS1;
      RIVET_LTSSM_POLLING_CONFIGURATION,
      RIVET_LTSSM_CFG_COMPLETE,
      RIVET_LTSSM_RECOVERY_RCVRCFG: return RIVET_MAC_OS_TS2;
      RIVET_LTSSM_CFG_IDLE,
      RIVET_LTSSM_L0,
      RIVET_LTSSM_RECOVERY_IDLE,
      RIVET_LTSSM_LOOPBACK_ENTRY,
      RIVET_LTSSM_LOOPBACK_ACTIVE: return RIVET_MAC_OS_IDLE;
      RIVET_LTSSM_L1_ENTRY:        return RIVET_MAC_OS_EIOS;
      RIVET_LTSSM_TX_L0S:
        return speed_ei ? RIVET_MAC_OS_NONE
                        : (l0s_exit ? RIVET_MAC_OS_FTS : RIVET_MAC_OS_EIOS);
      RIVET_LTSSM_RECOVERY_SPEED:
        return speed_ei ? RIVET_MAC_OS_NONE : RIVET_MAC_OS_EIOS;
      RIVET_LTSSM_HOT_RESET:
        return exit_eios ? RIVET_MAC_OS_EIOS : RIVET_MAC_OS_TS1;
      RIVET_LTSSM_DISABLED:
        return !dis_ts ? RIVET_MAC_OS_TS1
                       : (speed_ei ? RIVET_MAC_OS_NONE : RIVET_MAC_OS_EIOS);
      default:                     return RIVET_MAC_OS_NONE;
    endcase
  endfunction

  rivet_mac_os_type_e os_req_c, os_req_d, os_req_q;
  logic               os_req_valid_q;
  wire                os_req_live = IS_DOWNSTREAM && (state_q == RIVET_LTSSM_DISABLED);

  assign os_req_d       = os_req_of(state_d, speed_ei_d, l0s_exit_d, exit_eios_d, dis_ts_d);
  assign os_req_o       = os_req_live ? os_req_c : os_req_q;
  assign os_req_valid_o = os_req_live ? (os_req_c != RIVET_MAC_OS_NONE) : os_req_valid_q;

`ifndef SYNTHESIS
  always_ff @(posedge pclk_i) begin
    if (rst_ni && ((os_req_o != os_req_c) ||
                   (os_req_valid_o != (os_req_c != RIVET_MAC_OS_NONE))))
      $error("rivet_ltssm: registered ordered-set request %0d, state asks for %0d",
             os_req_o, os_req_c);
  end
`endif

  // ---------------------------------------------------------------------------
  // Next state and outputs
  // ---------------------------------------------------------------------------
  always_comb begin
    state_d         = state_q;
    lane_en_d       = lane_en_q;
    detect_map_d    = detect_map_q;
    detect_seen_d   = detect_seen_q;
    detect_prev_d   = detect_prev_q;
    detect_pass_d   = detect_pass_q;
    detect_wait_d   = detect_wait_q;
    link_num_d      = link_num_q;
    lane_num_d      = lane_num_q;
    link_pad_d      = link_pad_q;
    lane_pad_d      = lane_pad_q;
    rxpolarity_d    = rxpolarity_q;
    rx_seen_d       = rx_seen_q;
    link_up_d       = link_up_q;
    idle_to_rlock_d = idle_to_rlock_q;
    idle_rx_ok_d    = idle_rx_ok_q;
    remote_rate_d   = remote_rate_q;
    remote_nfts_d   = remote_nfts_q;
    rate_d          = rate_q;
    speed_ei_d      = speed_ei_q;
    exit_eios_d     = 1'b0;
    phy_ack_d       = phy_ack_q;
    lane_rev_d      = lane_rev_q;
    speed_chg_done_d = speed_chg_done_q;
    spd_same_d       = spd_same_q;
    spd_fail_d       = spd_fail_q;
    eq_req_d         = eq_req_q;
    eq_ap_d          = eq_ap_q;
    eq_ok_d          = eq_ok_q;
    dq_hold_d        = dq_hold_q;
    dq_p0_d          = dq_p0_q;
    dq_ack_d         = dq_ack_q;
    wake_d           = wake_q;
    dis_rx_ei_d      = (state_q == RIVET_LTSSM_DISABLED) && dis_rx_ei_q;
    dis_ts_d         = (state_q == RIVET_LTSSM_DISABLED) && dis_ts_q;
    // Two TS1s in a row with the Loopback bit make this side the slave.
    lb_rx_d          = lb_rx_q;
    if (ts1_any && rx_train_ctrl_i[RIVET_TS_TC_LOOPBACK])
      lb_rx_d = (lb_rx_q == 2'd2) ? 2'd2 : (lb_rx_q + 2'd1);
    else if (saw_any_ts)
      lb_rx_d = 2'd0;
    l0s_exit_d      = l0s_exit_q;
    l23_d           = l23_q;
    l1_pm_d         = l1_pm_q;
    rec_pend_d      = rec_pend_q;
    l1_rx_ei_d      = l1_rx_ei_q;
    tx_hot_reset_d  = tx_hot_reset_q;
    tx_disable_d    = tx_disable_q;

    os_req_c           = RIVET_MAC_OS_NONE;
    txdetectrx_o       = 1'b0;
    powerdown_o        = RIVET_PIPE_P0;
    as_mac_in_detect_o = 1'b0;
    as_cdr_hold_req_o  = 1'b0;
    as_mac_in_L0_o     = 1'b0;
    tx_train_ctrl_o    = 8'h00;

    unique case (state_q)
      // ---------------------------------------------------------------- Detect
      RIVET_LTSSM_DETECT_QUIET: begin
        // One PHY operation at a time: the rate change first, then P1.
        powerdown_o        = dq_p0_q ? RIVET_PIPE_P0 : RIVET_PIPE_P1;
        as_mac_in_detect_o = 1'b1;
        link_up_d          = 1'b0;
        lane_en_d          = {LANES{1'b1}};
        detect_map_d       = '0;
        detect_seen_d      = '0;
        detect_prev_d      = '0;
        detect_pass_d      = 1'b0;
        detect_wait_d      = 1'b0;
        link_pad_d         = 1'b1;
        lane_pad_d         = 1'b1;
        rxpolarity_d       = '0;
        idle_to_rlock_d    = 1'b0;
        idle_rx_ok_d       = 1'b0;
        rate_d             = RIVET_PIPE_RATE_GEN1;
        speed_ei_d         = 1'b0;
        phy_ack_d          = '0;
        lane_rev_d         = 1'b0;
        speed_chg_done_d   = 1'b0;
        spd_fail_d         = 1'b0;
        l0s_exit_d         = 1'b0;
        tx_hot_reset_d     = 1'b0;
        tx_disable_d       = 1'b0;

        dq_ack_d = dq_ack_q | phystatus_i;
        if (dq_ack_q == {LANES{1'b1}})
          dq_p0_d = 1'b0;
        // Back from a higher rate or from P0: 1 ms here, whatever the partner sends.
        if (dq_hold_q) begin
          if (timer_expired) begin
            dq_hold_d = 1'b0;
            dq_p0_d   = 1'b0;
          end
        end
        // 12 ms, or as soon as Electrical Idle is broken on any Lane.
        else if (timer_expired || (rxelecidle_i != {LANES{1'b1}}))
          state_d = RIVET_LTSSM_DETECT_ACTIVE;
      end

      RIVET_LTSSM_DETECT_ACTIVE: begin
        powerdown_o        = wake_p0_q ? RIVET_PIPE_P0 : RIVET_PIPE_P1;
        as_mac_in_detect_o = 1'b1;
        txdetectrx_o       = !detect_wait_q && !wake_q;

        if (wake_q) begin
          // Receivers found: P0 before the first TS1.
          if (wake_done)
            state_d = RIVET_LTSSM_POLLING_ACTIVE;
        end else if (detect_wait_q) begin
          // Partial detect: wait 12 ms, then repeat the detection sequence.
          if (timer_expired) begin
            detect_wait_d = 1'b0;
            detect_pass_d = 1'b1;
            detect_map_d  = '0;
            detect_seen_d = '0;
          end
        end else begin
          detect_seen_d = detect_seen_q | phystatus_i;
          detect_map_d  = detect_map_q  | rx_detected_i;

          if (detect_done) begin
            if (detect_all) begin
              lane_en_d = {LANES{1'b1}};
              wake_d    = 1'b1;
            end else if (detect_none) begin
              state_d = RIVET_LTSSM_DETECT_QUIET;
            end else if (!detect_pass_q) begin
              detect_prev_d = detect_map_q;
              detect_wait_d = 1'b1;
            end else if (detect_map_q == detect_prev_q) begin
              lane_en_d = detect_map_q;
              wake_d    = 1'b1;
            end else begin
              state_d = RIVET_LTSSM_DETECT_QUIET;
            end
          end
        end
      end

      // --------------------------------------------------------------- Polling
      RIVET_LTSSM_POLLING_ACTIVE: begin
        os_req_c = RIVET_MAC_OS_TS1; // Link and Lane numbers = PAD

        // Eight consecutive TS1 or TS2 with Link and Lane = PAD. A Gen3/4
        // partner (PG213 Endpoint) leaves Polling.Active after a few
        // milliseconds, so the rest of the burst is TS2. TS1-only matching
        // then times out back to Detect and the link never forms.
        if ((ts1_pad_all_i || ts2_pad_all_i) &&
            (os_sent_cnt_i >= 12'(N_TS1_POLLING))) begin
          state_d = RIVET_LTSSM_POLLING_CONFIGURATION;
        end else if (timer_expired) begin
          // Relaxed 24 ms path: any Lane that saw PAD TS1 or TS2 is enough.
          state_d = ((ts1_pad_any_i || ts2_pad_any_i) &&
                     (os_sent_cnt_i >= 12'(N_TS1_POLLING)))
                    ? RIVET_LTSSM_POLLING_CONFIGURATION
                    : RIVET_LTSSM_DETECT_QUIET;
        end
      end

      RIVET_LTSSM_POLLING_CONFIGURATION: begin
        os_req_c = RIVET_MAC_OS_TS2; // Link and Lane numbers = PAD

        // Receiver polarity inversion is decided here.
        rxpolarity_d = rxpolarity_q | polarity_inverted_i;

        if (ts2_pad_any_i) rx_seen_d = 1'b1;

        // Advance after first TS2(PAD) seen and N more TS2 sent. Do not require
        // ts2_pad_any on the exit cycle — peer bursts can drop the OS-RX
        // consecutive counter while we are still transmitting (seen with PG213 RP).
        if (rx_seen_q && (os_sent_cnt_i >= 12'(RIVET_N_TS_AFTER_RX)))
          state_d = RIVET_LTSSM_CFG_LINKWIDTH_START;
        else if (timer_expired)
          state_d = RIVET_LTSSM_DETECT_QUIET;
      end

      // --------------------------------------------------------- Configuration
      RIVET_LTSSM_CFG_LINKWIDTH_START: begin
        os_req_c = RIVET_MAC_OS_TS1;

        if (IS_DOWNSTREAM) begin
          // Downstream Port: offer a Link number with Lane# still PAD.
          link_num_d = DP_LINK_NUM;
          link_pad_d = 1'b0;
          if (ts1_link_all_i && (rx_link_num_i == DP_LINK_NUM))
            state_d = RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT;
          else if (timer_expired)
            state_d = RIVET_LTSSM_DETECT_QUIET;
        end else begin
          // Upstream Port: adopt Link# from Downstream and narrow lane_en to
          // Lanes that actually received a non-PAD Link number (partner may be
          // narrower than our port — docs/mac.md §7.1).
          if (ts1_link_any_i) begin
            automatic logic [LANES-1:0] offered = lane_en_q & ts1_link_lanes_i;
            if (offered != '0) begin
              lane_en_d  = offered;
              link_num_d = rx_link_num_i;
              link_pad_d = 1'b0;
              state_d    = RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT;
            end else if (timer_expired) begin
              state_d = RIVET_LTSSM_DETECT_QUIET;
            end
          end else if (timer_expired) begin
            state_d = RIVET_LTSSM_DETECT_QUIET;
          end
        end
        // Two TS1s in a row with the Loopback bit: Loopback slave.
        if (lb_rx_d == 2'd2)
          state_d = RIVET_LTSSM_LOOPBACK_ENTRY;
      end

      RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT: begin
        os_req_c = RIVET_MAC_OS_TS1;

        if (IS_DOWNSTREAM) begin
          // Downstream Port: assign sequential Lane numbers on enabled Lanes.
          // Also accept TS2 with numbers — the Upstream Port may already have
          // raced into Configuration.Complete while we were still here.
          lane_num_d = default_lane_num;
          lane_pad_d = 1'b0;
          if (lane_num_match && (ts1_lane_all_i || ts2_cfg_all_i))
            state_d = RIVET_LTSSM_CFG_LANENUM_WAIT;
          else if (timer_expired)
            state_d = RIVET_LTSSM_DETECT_QUIET;
        end else begin
          // Upstream: optionally tighten further to Lanes with numbered Lane#.
          // Adopt forward (0..W-1) or full reverse (W-1..0) only; exotic maps
          // stay here until timeout → Detect.
          if (ts1_lane_any_i) begin
            automatic logic [LANES-1:0] numbered = lane_en_q & ts1_lane_lanes_i;
            if (numbered != '0)
              lane_en_d = numbered;
          end
          if (ts1_lane_all_i) begin
            automatic logic [LANES-1:0] en_now = lane_en_d;
            if (lanes_num_forward(en_now, rx_lane_num_i)) begin
              lane_num_d = rx_lane_num_i;
              lane_pad_d = 1'b0;
              lane_rev_d = 1'b0;
              state_d    = RIVET_LTSSM_CFG_LANENUM_WAIT;
            end else if (lanes_num_reverse(en_now, rx_lane_num_i)) begin
              // Logical MAC view becomes sequential; pipe map flips wires.
              lane_num_d = default_lane_num;
              lane_pad_d = 1'b0;
              lane_rev_d = 1'b1;
              state_d    = RIVET_LTSSM_CFG_LANENUM_WAIT;
            end
          end else if (timer_expired) begin
            state_d = RIVET_LTSSM_DETECT_QUIET;
          end
        end
      end

      RIVET_LTSSM_CFG_LANENUM_WAIT: begin
        os_req_c = RIVET_MAC_OS_TS1;

        // ts2_cfg: peer reached Complete first; numbers still latch in os_rx.
        if (lane_num_match && (ts1_lane_all_i || ts2_cfg_all_i)) begin
          state_d = RIVET_LTSSM_CFG_LANENUM_ACCEPT;
        end else if (ts1_lane_all_i && !lane_num_match) begin
          // Upstream may be told a new set; Downstream keeps its assignment.
          // Once reverse is sticky, ignore remapped RX "forward" looks until Detect.
          if (!IS_DOWNSTREAM && !lane_rev_q) begin
            if (lanes_num_forward(lane_en_q, rx_lane_num_i)) begin
              lane_num_d = rx_lane_num_i;
              lane_rev_d = 1'b0;
            end else if (lanes_num_reverse(lane_en_q, rx_lane_num_i)) begin
              lane_num_d = default_lane_num;
              lane_rev_d = 1'b1;
            end
          end
        end else if (timer_expired) begin
          state_d = RIVET_LTSSM_DETECT_QUIET;
        end
      end

      RIVET_LTSSM_CFG_LANENUM_ACCEPT: begin
        os_req_c = RIVET_MAC_OS_TS1;

        // Only act on fresh evidence, so a mismatch cannot ping-pong with
        // Lanenum.Wait at zero delay and reload the timeout forever.
        // Accept TS2 numbered sets so a peer that already entered Complete
        // cannot leave us stranded on TS1-only exits.
        if (lane_num_match && (ts1_lane_all_i || ts2_cfg_all_i)) begin
          state_d = RIVET_LTSSM_CFG_COMPLETE;
        end else if (ts1_lane_all_i && !lane_num_match) begin
          if (!IS_DOWNSTREAM) begin
            lane_num_d = rx_lane_num_i;
            state_d    = RIVET_LTSSM_CFG_LANENUM_WAIT;
          end
        end else if (timer_expired) begin
          state_d = RIVET_LTSSM_DETECT_QUIET;
        end
      end

      RIVET_LTSSM_CFG_COMPLETE: begin
        os_req_c = RIVET_MAC_OS_TS2;

        if (ts2_cfg_any_i) begin
          rx_seen_d     = 1'b1;
          remote_rate_d = rx_rate_id_i; // peer speed capability for Recovery
          remote_nfts_d = rx_n_fts_i;   // N_FTS to use when leaving L0s
        end

        if (ts2_cfg_all_i && rx_seen_q && deskew_done_i &&
            (os_sent_cnt_i >= 12'(RIVET_N_TS_AFTER_RX)))
          state_d = RIVET_LTSSM_CFG_IDLE;
        else if (timer_expired)
          state_d = RIVET_LTSSM_DETECT_QUIET;
      end

      RIVET_LTSSM_CFG_IDLE: begin
        os_req_c  = RIVET_MAC_OS_IDLE;
        link_up_d = 1'b1; // LinkUp is set here, not on L0 entry (Base §4.2.6.3.6)

        // docs/ltssm.xlsx Transition #19 / §4.2.6.3.6:
        //   L0 after 8 consecutive Idle Symbol Times on all configured Lanes
        //   AND 16 Idle Symbols sent after receiving one.
        // Start the TX count on the first Idle Symbol (not after 8-consec).
        if (idle_sym_any_i) rx_seen_d = 1'b1;

        // Latch the 8-consecutive RX condition once met — peer SKP / brief
        // gaps must not drop the exit after TX has already counted past 16
        // (same sticky pattern as Polling.Configuration vs PG213).
        if (idle_all_i) idle_rx_ok_d = 1'b1;

        if (idle_rx_ok_q && rx_seen_q && (os_sent_cnt_i >= 12'(RIVET_N_IDLE_TX))) begin
          state_d = RIVET_LTSSM_L0;
        end else if (timer_expired) begin
          if (!idle_to_rlock_q) begin
            idle_to_rlock_d = 1'b1;
            state_d         = RIVET_LTSSM_RECOVERY_RCVRLOCK;
          end else begin
            state_d = RIVET_LTSSM_DETECT_QUIET;
          end
        end
      end

      // -------------------------------------------------------------------- L0
      RIVET_LTSSM_L0: begin
        os_req_c         = RIVET_MAC_OS_IDLE; // DLL payload arrives with the DLL
        as_mac_in_L0_o   = 1'b1;
        speed_chg_done_d = 1'b0;
        speed_ei_d       = 1'b0;
        l0s_exit_d       = 1'b0;

        // A TS1 or TS2 on any configured Lane: the partner is in Recovery
        // (retrain, speed change, Hot Reset, Disable; Base 4.2.6.5).
        // A packet on the wire is finished first: leaving L0 inside one would
        // end a TLP with no END or EDB (4.2.2). The trigger is held meanwhile.
        if (rx_err_i || rxvalid_lost || nak_storm_i || ts_rx_any_i || rec_pend_q) begin
          rec_pend_d = 1'b1;
          if (!tx_pkt_busy_i)
            state_d = RIVET_LTSSM_RECOVERY_RCVRLOCK;
        end else if (aspm_l1_req_i || pm_enter_l1_i || pm_enter_l23_i) begin
          if (!tx_pkt_busy_i) begin
            l23_d   = pm_enter_l23_i;
            l1_pm_d = pm_enter_l1_i || pm_enter_l23_i;
            state_d = RIVET_LTSSM_L1_ENTRY;
          end
        end
        else if (aspm_l0s_req_i)
          state_d = RIVET_LTSSM_TX_L0S;
        else if (IS_DOWNSTREAM && hot_reset_req_i) begin
          // Directed Hot Reset: Recovery first, with the Hot Reset bit set
          // on the TS, then Hot Reset. The request is held by the TB until
          // the link partner has seen it.
          tx_hot_reset_d = 1'b1;
          state_d        = RIVET_LTSSM_RECOVERY_RCVRLOCK;
        end else if (IS_DOWNSTREAM && link_disable_req_i) begin
          tx_disable_d = 1'b1;
          state_d      = RIVET_LTSSM_RECOVERY_RCVRLOCK;
        end
      end

      // Tx_L0s (minimal ASPM): EIOS → Electrical Idle (P0s) while requested;
      // on release send N_FTS FTS and return to L0. Replay is frozen outside L0.
      RIVET_LTSSM_TX_L0S: begin
        if (!speed_ei_q && !l0s_exit_q) begin
          // Enter: EIOS, then Electrical Idle.
          os_req_c  = RIVET_MAC_OS_EIOS;
          phy_ack_d = '0;
          if (os_sent_cnt_i >= 12'd2)
            speed_ei_d = 1'b1;
        end else if (speed_ei_q) begin
          // Idle: TX in EI until the request drops.
          os_req_c    = RIVET_MAC_OS_NONE;
          powerdown_o = wake_p0_q ? RIVET_PIPE_P0 : RIVET_PIPE_P0S;
          phy_ack_d   = phy_ack_q | phystatus_i;
          if (wake_done) begin
            wake_d     = 1'b0;
            speed_ei_d = 1'b0;
            l0s_exit_d = 1'b1;
          end else if (!aspm_l0s_req_i && low_pwr_done) begin
            wake_d     = 1'b1;
          end
        end else begin
          // Exit: FTS, then L0.
          os_req_c = RIVET_MAC_OS_FTS;
          if (os_sent_cnt_i >= l0s_fts_count)
            state_d = RIVET_LTSSM_L0;
        end
      end

      // L1 and L2/L3 Ready: EIOS, then Electrical Idle in P1 (4.2.6.7, 4.2.6.8).
      // Once the partner has gone idle too, its exit from Electrical Idle
      // ends the state: L1 to Recovery, L2/L3 Ready to Detect (the platform
      // powered back on). PCLK keeps running: P2 is not used.
      RIVET_LTSSM_L1_ENTRY: begin
        os_req_c   = RIVET_MAC_OS_EIOS;
        l1_rx_ei_d = 1'b0;
        phy_ack_d  = '0;
        if (os_sent_cnt_i >= 12'd2) begin
          speed_ei_d = 1'b1;
          state_d    = l23_q ? RIVET_LTSSM_L2_IDLE : RIVET_LTSSM_L1_IDLE;
        end
      end

      RIVET_LTSSM_L1_IDLE, RIVET_LTSSM_L2_IDLE: begin
        os_req_c    = RIVET_MAC_OS_NONE;
        powerdown_o = wake_p0_q ? RIVET_PIPE_P0 : RIVET_PIPE_P1;
        phy_ack_d   = phy_ack_q | phystatus_i;
        if (wake_q) begin
          if (wake_done)
            state_d = RIVET_LTSSM_RECOVERY_RCVRLOCK;
        end
        // ASPM L1 (bench only: the request is tied off in the MAC) ends when
        // the request drops, retraining through Detect.
        else if (!l1_pm_q && !aspm_l1_req_i)
          state_d = RIVET_LTSSM_DETECT_QUIET;
        else if ((rxelecidle_i & lane_en_q) == lane_en_q)
          l1_rx_ei_d = 1'b1;
        else if (l1_rx_ei_q && ((state_q == RIVET_LTSSM_L2_IDLE) || low_pwr_done)) begin
          l23_d   = 1'b0;
          l1_pm_d = 1'b0;
          if (state_q == RIVET_LTSSM_L2_IDLE)
            state_d = RIVET_LTSSM_DETECT_QUIET;
          else
            wake_d  = 1'b1;
        end
      end

      // Recovery ladder: RcvrLock → RcvrCfg → (optional Speed) → Idle → L0.
      // Speed change requires both sides to set TS rate-ID bit 7; at most one
      // change per Recovery visit, to the highest rate both advertise (16.0 GT/s
      // only from 8.0 GT/s).
      RIVET_LTSSM_RECOVERY_RCVRLOCK: begin
        os_req_c    = RIVET_MAC_OS_TS1;
        link_pad_d  = 1'b0;
        lane_pad_d  = 1'b0;
        speed_ei_d  = 1'b0;
        phy_ack_d   = '0;
        if (ts1_link_any_i || ts1_lane_any_i || ts2_cfg_any_i ||
            ts1_pad_any_i || ts2_pad_any_i)
          rx_seen_d = 1'b1;
        // The partner's data rates as it advertises them now: a partner
        // back from a downshift asks for the higher rate again here.
        // 8b/10b only: at 128b/130b the rate is not decoded here.
        if ((ts1_link_any_i || ts1_lane_any_i || ts2_cfg_any_i) && !rivet_pipe_block_rate(rate_q))
          remote_rate_d = rx_rate_id_i;
        // Upstream reacts to a received Hot Reset / Disable bit. Downstream
        // originates those bits and must not take the same entries.
        if (!IS_DOWNSTREAM && rx_hot_reset)
          state_d = RIVET_LTSSM_HOT_RESET;
        else if (!IS_DOWNSTREAM && rx_disable)
          state_d = RIVET_LTSSM_DISABLED;
        // Eight consecutive TS1 or TS2 on every configured lane: a TS cut short
        // ends the run (4.2.4.1).
        else if (rx_seen_q && ts_lock_all_i && (os_sent_cnt_i >= 12'(RIVET_N_TS_AFTER_RX)) &&
                 (!ext_synch_i || (os_sent_cnt_i >= 12'(N_TS1_POLLING))))
          state_d = RIVET_LTSSM_RECOVERY_RCVRCFG;
        else if (timer_expired) begin
          // No lock above 2.5 GT/s, just after the change or later: go to a
          // lower rate, as the partner does. Detect only if that fails too
          // (4.2.6.4.1).
          spd_fail_d = (rate_q != RIVET_PIPE_RATE_GEN1);
          state_d    = spd_fail_d ? RIVET_LTSSM_RECOVERY_SPEED : RIVET_LTSSM_DETECT_QUIET;
        end
      end

      RIVET_LTSSM_RECOVERY_RCVRCFG: begin
        os_req_c   = RIVET_MAC_OS_TS2;
        link_pad_d = 1'b0;
        lane_pad_d = 1'b0;
        if (ts2_cfg_any_i || ts2_pad_any_i)
          rx_seen_d = 1'b1;
        // The partner's data rates now, for Recovery.Speed (8b/10b).
        if (ts2_cfg_any_i && !rivet_pipe_block_rate(rate_q))
          remote_rate_d = rx_rate_id_i;
        if (!IS_DOWNSTREAM && rx_hot_reset)
          state_d = RIVET_LTSSM_HOT_RESET;
        else if (!IS_DOWNSTREAM && rx_disable)
          state_d = RIVET_LTSSM_DISABLED;
        else if (rx_seen_q && (os_sent_cnt_i >= 12'(RIVET_N_TS_AFTER_RX))) begin
          if (IS_DOWNSTREAM && tx_hot_reset_q)
            state_d = RIVET_LTSSM_HOT_RESET;
          else if (IS_DOWNSTREAM && tx_disable_q)
            state_d = RIVET_LTSSM_DISABLED;
          else if (mutual_speed_chg) begin
            if (os_sent_cnt_i >= n_ts2_speed)
              state_d = RIVET_LTSSM_RECOVERY_SPEED;
          end else
            state_d = RIVET_LTSSM_RECOVERY_IDLE;
        end else if (timer_expired)
          state_d = RIVET_LTSSM_DETECT_QUIET;
      end

      RIVET_LTSSM_RECOVERY_SPEED: begin
        // Send EIOS, then Electrical Idle + PIPE rate change; PhyStatus → RcvrLock.
        if (!speed_ei_q) begin
          os_req_c = RIVET_MAC_OS_EIOS;
          if (os_sent_cnt_i >= 12'd2) begin
            speed_ei_d = 1'b1;
            // Gen3 → 16.0 GT/s, else Gen1 or Gen2 → 8.0 GT/s; at 8.0 or 16.0 GT/s
            // otherwise the same rate; else the highest 8b/10b rate both
            // advertised in Recovery.RcvrCfg.
            // A failed change goes back to the rate before it, a rate that no
            // longer works to 2.5 GT/s (4.2.6.4.3).
            if (spd_fail_q)
              rate_d = (speed_chg_done_q && (rate_l0_q != rate_q)) ? rate_l0_q
                                                                   : RIVET_PIPE_RATE_GEN1;
            else if (want_gen4)
              rate_d = RIVET_PIPE_RATE_GEN4;
            else if (want_gen3)
              rate_d = RIVET_PIPE_RATE_GEN3;
            else if (rivet_pipe_block_rate(rate_q))
              rate_d = rate_q;
            else if (remote_gen2_ok)
              rate_d = RIVET_PIPE_RATE_GEN2;
            else
              rate_d = RIVET_PIPE_RATE_GEN1;
            speed_chg_done_d = 1'b1;
            spd_fail_d = 1'b0;
            phy_ack_d  = '0;
            spd_same_d = (rate_d == rate_q);
            // Equalization: once for each rate, and again when the partner
            // sent EQ TS2s before the change from an 8b/10b rate.
            eq_ap_d  = 1'b0;
            eq_req_d = rivet_pipe_block_rate(rate_d) &&
                       (!eq_ok_q[rate_d == RIVET_PIPE_RATE_GEN4] ||
                        (eq_ts2_i && !rivet_pipe_block_rate(rate_q)));
          end
        end else begin
          os_req_c  = RIVET_MAC_OS_NONE;
          phy_ack_d = phy_ack_q | (phystatus_i & lane_en_q);
          // A PHY reports a rate change on PhyStatus; at the same rate
          // there is none to wait for.
          if ((spd_same_q || ((phy_ack_d & lane_en_q) == lane_en_q)) && spd_ei_done) begin
            if (!eq_req_q)
              state_d = RIVET_LTSSM_RECOVERY_RCVRLOCK;
            else begin
              // The transmitter starts with its preset already set.
              eq_ap_d = 1'b1;
              if (eq_ap_q && eq_ready_i)
                state_d = IS_DOWNSTREAM ? RIVET_LTSSM_RCVRY_EQ1 : RIVET_LTSSM_RCVRY_EQ0;
            end
          end
        end
        if (timer_expired)
          state_d = RIVET_LTSSM_DETECT_QUIET;
      end

      RIVET_LTSSM_RECOVERY_IDLE: begin
        os_req_c = RIVET_MAC_OS_IDLE;
        if (idle_all_i)
          idle_rx_ok_d = 1'b1;
        if (idle_sym_any_i && !rx_seen_q)
          rx_seen_d = 1'b1;
        // A Downstream Port directed to Hot Reset or Disable after its
        // Recovery.RcvrCfg sends TS1s with the bit while this side already
        // waits for Idle data (4.2.6.4.5).
        if (!IS_DOWNSTREAM && rx_hot_reset)
          state_d = RIVET_LTSSM_HOT_RESET;
        else if (!IS_DOWNSTREAM && rx_disable)
          state_d = RIVET_LTSSM_DISABLED;
        else if (lb_rx_d == 2'd2)
          state_d = RIVET_LTSSM_LOOPBACK_ENTRY;
        else if (idle_rx_ok_q && rx_seen_q &&
            (os_sent_cnt_i >= 12'(RIVET_N_TS_AFTER_RX)))
          state_d = RIVET_LTSSM_L0;
        else if (timer_expired)
          state_d = RIVET_LTSSM_DETECT_QUIET;
      end

      // Hot Reset. Upstream leaves on the 2 ms timer. Downstream keeps
      // transmitting the bit while hot_reset_req_i is high, then leaves once
      // the timer has also expired.
      RIVET_LTSSM_HOT_RESET: begin
        os_req_c        = RIVET_MAC_OS_TS1;
        tx_train_ctrl_o = 8'h01 << RIVET_TS_TC_HOT_RESET;
        link_pad_d      = 1'b0;
        lane_pad_d      = 1'b0;
        link_up_d       = 1'b0;
        // Then an EIOS sequence before Electrical Idle in Detect.Quiet
        // (4.2.4.2): two EIOSs, enough at either 8b/10b rate.
        exit_eios_d = exit_eios_q ||
                      (IS_DOWNSTREAM ? (!hot_reset_req_i && timer_expired) : timer_expired);
        if (exit_eios_q) begin
          os_req_c        = RIVET_MAC_OS_EIOS;
          tx_train_ctrl_o = 8'h00;
          if (os_sent_cnt_i >= 12'd2)
            state_d = RIVET_LTSSM_DETECT_QUIET;
        end
      end

      // Disabled. Downstream keeps sending the Disable Link bit while the
      // request is high so the partner can enter Disabled, then EIOS and
      // Detect when the request drops. Upstream: EIOS, Electrical Idle, timer.
      RIVET_LTSSM_DISABLED: begin
        link_up_d  = 1'b0;
        link_pad_d = 1'b0;
        lane_pad_d = 1'b0;
        // An Upstream Port sends 16 TS1s with Disable Link, then its EIOS
        // (4.2.6.9: 16 to 32).
        // The bit stays set in Disabled: a TS1 already started when the count
        // is reached still carries it.
        if (!IS_DOWNSTREAM)
          tx_train_ctrl_o[RIVET_TS_TC_DISABLE] = 1'b1;
        if (IS_DOWNSTREAM && link_disable_req_i) begin
          os_req_c = RIVET_MAC_OS_TS1;
        end else if (!IS_DOWNSTREAM && !dis_ts_q) begin
          os_req_c = RIVET_MAC_OS_TS1;
          if (os_sent_cnt_i >= 12'd16)
            dis_ts_d = 1'b1;
        end else if (!speed_ei_q) begin
          os_req_c = RIVET_MAC_OS_EIOS;
          if (os_sent_cnt_i >= 12'd2)
            speed_ei_d = 1'b1;
        end else begin
          os_req_c    = RIVET_MAC_OS_NONE;
          powerdown_o = RIVET_PIPE_P1;
        end
        // Upstream: once this side is idle and the receiver has gone
        // electrically idle too, an Electrical Idle exit means the
        // Downstream Port left Disabled; follow it to Detect. Without one,
        // the 2 ms timeout (4.2.6.9).
        if (speed_ei_q && ((rxelecidle_i & lane_en_q) == lane_en_q))
          dis_rx_ei_d = 1'b1;
        if (IS_DOWNSTREAM) begin
          if (!link_disable_req_i && speed_ei_q)
            state_d = RIVET_LTSSM_DETECT_QUIET;
        end else if (timer_expired ||
                     (dis_rx_ei_q && ((rxelecidle_i & lane_en_q) != lane_en_q))) begin
          state_d = RIVET_LTSSM_DETECT_QUIET;
        end
      end

      // Equalization at 8.0 and 16.0 GT/s (4.2.6.4.2). rivet_mac_eq fills the
      // TS1s and works on the requests. An Upstream Port starts in phase 0, a
      // Downstream Port in phase 1. Without an answer in time the link goes
      // back to a lower rate.
      RIVET_LTSSM_RCVRY_EQ0: begin
        os_req_c   = RIVET_MAC_OS_TS1;
        link_pad_d = 1'b0;
        lane_pad_d = 1'b0;
        speed_ei_d = 1'b0;
        if (eq_ec_i[1])
          state_d = RIVET_LTSSM_RCVRY_EQ1;
        else if (timer_expired) begin
          spd_fail_d = 1'b1;
          state_d    = RIVET_LTSSM_RECOVERY_SPEED;
        end
      end

      RIVET_LTSSM_RCVRY_EQ1: begin
        os_req_c   = RIVET_MAC_OS_TS1;
        link_pad_d = 1'b0;
        lane_pad_d = 1'b0;
        speed_ei_d = 1'b0;
        if (IS_DOWNSTREAM ? eq_ec_i[1] : eq_ec_i[2])
          state_d = RIVET_LTSSM_RCVRY_EQ2;
        else if (!IS_DOWNSTREAM && eq_ec_i[0]) begin
          // The Downstream Port leaves out phases 2 and 3.
          eq_ok_d[rate_q == RIVET_PIPE_RATE_GEN4] = 1'b1;
          state_d = RIVET_LTSSM_RECOVERY_RCVRLOCK;
        end else if (timer_expired) begin
          spd_fail_d = 1'b1;
          state_d    = RIVET_LTSSM_RECOVERY_SPEED;
        end
      end

      RIVET_LTSSM_RCVRY_EQ2: begin
        os_req_c   = RIVET_MAC_OS_TS1;
        link_pad_d = 1'b0;
        lane_pad_d = 1'b0;
        if (IS_DOWNSTREAM ? eq_ec_i[3] : eq_done_i)
          state_d = RIVET_LTSSM_RCVRY_EQ3;
        else if (timer_expired) begin
          spd_fail_d = 1'b1;
          state_d    = RIVET_LTSSM_RECOVERY_SPEED;
        end
      end

      RIVET_LTSSM_RCVRY_EQ3: begin
        os_req_c   = RIVET_MAC_OS_TS1;
        link_pad_d = 1'b0;
        lane_pad_d = 1'b0;
        if (IS_DOWNSTREAM ? eq_done_i : eq_ec_i[0]) begin
          eq_ok_d[rate_q == RIVET_PIPE_RATE_GEN4] = 1'b1;
          state_d = RIVET_LTSSM_RECOVERY_RCVRLOCK;
        end else if (timer_expired) begin
          spd_fail_d = 1'b1;
          state_d    = RIVET_LTSSM_RECOVERY_SPEED;
        end
      end

      // Loopback slave (4.2.6.10), from Recovery.Idle or
      // Configuration.Linkwidth.Start on two TS1s in a row with the Loopback
      // bit. At 8b/10b the slave goes straight to Loopback.Active, which
      // retransmits the received symbols (loopback_o). The master's EIOS, then
      // its Electrical Idle, ends it: Loopback.Exit keeps the transmitter
      // idle for 2 ms, then Detect.
      RIVET_LTSSM_LOOPBACK_ENTRY: begin
        os_req_c  = RIVET_MAC_OS_IDLE;
        link_up_d = 1'b0;
        state_d   = RIVET_LTSSM_LOOPBACK_ACTIVE;
      end

      RIVET_LTSSM_LOOPBACK_ACTIVE: begin
        os_req_c  = RIVET_MAC_OS_IDLE;
        link_up_d = 1'b0;
        if ((rxelecidle_i & lane_en_q) == lane_en_q)
          state_d = RIVET_LTSSM_LOOPBACK_EXIT;
      end

      RIVET_LTSSM_LOOPBACK_EXIT: begin
        os_req_c  = RIVET_MAC_OS_NONE;
        link_up_d = 1'b0;
        if (timer_expired)
          state_d = RIVET_LTSSM_DETECT_QUIET;
      end

      default: state_d = RIVET_LTSSM_DETECT_QUIET;
    endcase

    // Reset the "consecutive since entry" bookkeeping when the state changes.
    if (state_d != state_q) begin
      rx_seen_d    = 1'b0;
      idle_rx_ok_d = 1'b0;
      wake_d       = 1'b0;
    end
    // Electrical Idle ends with the first TS1 of the next state, not a cycle
    // later: at a block rate that cycle holds the start of the EIEOS.
    if ((state_d == RIVET_LTSSM_RECOVERY_RCVRLOCK) || (state_d == RIVET_LTSSM_RCVRY_EQ0) ||
        (state_d == RIVET_LTSSM_RCVRY_EQ1))
      speed_ei_d = 1'b0;
    if ((state_d == RIVET_LTSSM_DETECT_QUIET) && (state_q != RIVET_LTSSM_DETECT_QUIET)) begin
      // Also from P0 at 2.5 GT/s: the PHY has to reach P1 before a receiver
      // detection, or its PhyStatus would be taken for the detection result.
      dq_hold_d = (rate_q != RIVET_PIPE_RATE_GEN1) || (powerdown_o == RIVET_PIPE_P0);
      dq_p0_d   = (rate_q != RIVET_PIPE_RATE_GEN1) && (powerdown_o == RIVET_PIPE_P0);
      dq_ack_d  = '0;
    end

    // Sticky from the L0 request through Recovery, so the Hot Reset bit is
    // already on the TS before the Hot Reset state itself.
    if (tx_hot_reset_q)
      tx_train_ctrl_o[RIVET_TS_TC_HOT_RESET] = 1'b1;
    if (tx_disable_q)
      tx_train_ctrl_o[RIVET_TS_TC_DISABLE] = 1'b1;
  end

  assign state_change  = (state_d != state_q);
  assign capture_clr_o = state_change;
  assign os_cnt_clr_o  = state_change ||
                         ((state_q == RIVET_LTSSM_HOT_RESET) && (exit_eios_d != exit_eios_q)) ||
                         ((state_q == RIVET_LTSSM_DISABLED) && IS_DOWNSTREAM && link_disable_req_i) ||
                         ((state_q == RIVET_LTSSM_DISABLED) && (dis_ts_d != dis_ts_q)) ||
                         ((state_q == RIVET_LTSSM_TX_L0S) &&
                          ((speed_ei_d != speed_ei_q) ||
                           (l0s_exit_d != l0s_exit_q))) ||
                         (((state_q == RIVET_LTSSM_POLLING_CONFIGURATION) ||
                           (state_q == RIVET_LTSSM_CFG_COMPLETE) ||
                           (state_q == RIVET_LTSSM_CFG_IDLE) ||
                           (state_q == RIVET_LTSSM_RECOVERY_RCVRLOCK) ||
                           (state_q == RIVET_LTSSM_RECOVERY_RCVRCFG) ||
                           (state_q == RIVET_LTSSM_RECOVERY_IDLE)) && !rx_seen_q);

  // ---------------------------------------------------------------------------
  // Timeout counter (one shared instance; states are mutually exclusive)
  // ---------------------------------------------------------------------------
  // PCLK is 125 MHz at 2.5 GT/s and 250 MHz above.
  wire fast_pclk = (rate_q != RIVET_PIPE_RATE_GEN1);
  always_comb begin
    unique case (state_d)
      RIVET_LTSSM_DETECT_QUIET:          timer_limit = dq_hold_d ? T_DETECT_RATE_CYC
                                                                 : T_DETECT_QUIET_CYC;
      RIVET_LTSSM_DETECT_ACTIVE:         timer_limit = wake_d ? T_DETECT_RATE_CYC
                                                              : T_DETECT_RETRY_CYC;
      RIVET_LTSSM_L1_IDLE,
      RIVET_LTSSM_TX_L0S:                timer_limit = T_DETECT_RATE_CYC;
      RIVET_LTSSM_POLLING_ACTIVE:        timer_limit = T_POLL_ACTIVE_CYC;
      RIVET_LTSSM_POLLING_CONFIGURATION: timer_limit = T_POLL_CFG_CYC;
      RIVET_LTSSM_CFG_LINKWIDTH_START,
      RIVET_LTSSM_CFG_LINKWIDTH_ACCEPT,
      RIVET_LTSSM_CFG_LANENUM_ACCEPT,
      RIVET_LTSSM_CFG_LANENUM_WAIT:      timer_limit = T_CONFIG_CYC;
      RIVET_LTSSM_CFG_COMPLETE:          timer_limit = T_CFG_COMPLETE_CYC;
      RIVET_LTSSM_CFG_IDLE:              timer_limit = T_CFG_IDLE_CYC;
      RIVET_LTSSM_RECOVERY_RCVRLOCK,
      RIVET_LTSSM_RECOVERY_RCVRCFG,
      RIVET_LTSSM_RECOVERY_IDLE:         timer_limit = fast_pclk ? 2 * T_RCVRLOCK_CYC
                                                                 : T_RCVRLOCK_CYC;
      RIVET_LTSSM_RECOVERY_SPEED:        timer_limit = T_SPEED_CYC;
      // Upstream Port 12, 12, 24 and 32 ms, Downstream Port 24, 32 and 24 ms.
      RIVET_LTSSM_RCVRY_EQ0:             timer_limit = 3 * T_EQ_4MS_CYC;
      RIVET_LTSSM_RCVRY_EQ1:             timer_limit = IS_DOWNSTREAM ? 6 * T_EQ_4MS_CYC
                                                                     : 3 * T_EQ_4MS_CYC;
      RIVET_LTSSM_RCVRY_EQ2:             timer_limit = IS_DOWNSTREAM ? 8 * T_EQ_4MS_CYC
                                                                     : 6 * T_EQ_4MS_CYC;
      RIVET_LTSSM_RCVRY_EQ3:             timer_limit = IS_DOWNSTREAM ? 6 * T_EQ_4MS_CYC
                                                                     : 8 * T_EQ_4MS_CYC;
      RIVET_LTSSM_HOT_RESET:             timer_limit = fast_pclk ? 2 * T_HOT_RESET_CYC
                                                                 : T_HOT_RESET_CYC;
      RIVET_LTSSM_DISABLED:              timer_limit = fast_pclk ? 2 * T_DISABLED_CYC
                                                                 : T_DISABLED_CYC;
      RIVET_LTSSM_LOOPBACK_EXIT:         timer_limit = T_DISABLED_CYC;
      default:                           timer_limit = T_DETECT_QUIET_CYC;
    endcase
  end

  // Reload on entry, on the first cycle after reset (Detect.Quiet is entered by
  // reset, not by a transition), when Detect.Active starts its retry wait,
  // when the 1 ms for the PHY ends in Detect.Quiet, and when the PHY is woken.
  logic timer_init_q;

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) timer_init_q <= 1'b1;
    else         timer_init_q <= 1'b0;
  end

  assign timer_load = state_change || timer_init_q ||
                      (!detect_wait_q && detect_wait_d) || (dq_hold_q && !dq_hold_d) ||
                      (!wake_q && wake_d);

  rivet_mac_timer #(
    .WIDTH (RIVET_LTSSM_TIMER_W)
  ) u_timer (
    .pclk_i    (pclk_i),
    .rst_ni    (rst_ni),
    .load_i    (timer_load),
    .limit_i   (timer_limit),
    .expired_o (timer_expired)
  );

  // ---------------------------------------------------------------------------
  // State
  // ---------------------------------------------------------------------------
  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q         <= RIVET_LTSSM_DETECT_QUIET;
      lane_en_q       <= {LANES{1'b1}};
      detect_map_q    <= '0;
      detect_seen_q   <= '0;
      detect_prev_q   <= '0;
      detect_pass_q   <= 1'b0;
      detect_wait_q   <= 1'b0;
      link_num_q      <= '0;
      lane_num_q      <= '0;
      link_pad_q      <= 1'b1;
      lane_pad_q      <= 1'b1;
      rxpolarity_q    <= '0;
      rx_seen_q       <= 1'b0;
      link_up_q       <= 1'b0;
      idle_to_rlock_q <= 1'b0;
      idle_rx_ok_q    <= 1'b0;
      remote_rate_q   <= '0;
      remote_nfts_q   <= '0;
      rate_q          <= RIVET_PIPE_RATE_GEN1;
      speed_ei_q      <= 1'b0;
      exit_eios_q     <= 1'b0;
      phy_ack_q       <= '0;
      lane_rev_q      <= 1'b0;
      speed_chg_done_q <= 1'b0;
      spd_same_q       <= 1'b0;
      spd_fail_q       <= 1'b0;
      dq_hold_q        <= 1'b0;
      dq_p0_q          <= 1'b0;
      dq_ack_q         <= '0;
      wake_q           <= 1'b0;
      dis_rx_ei_q      <= 1'b0;
      dis_ts_q         <= 1'b0;
      lb_rx_q          <= 2'd0;
      rate_l0_q       <= RIVET_PIPE_RATE_GEN1;
      eq_req_q        <= 1'b0;
      eq_ap_q         <= 1'b0;
      eq_ok_q         <= 2'b00;
      l0s_exit_q      <= 1'b0;
      l23_q           <= 1'b0;
      l1_pm_q         <= 1'b0;
      rec_pend_q      <= 1'b0;
      l1_rx_ei_q      <= 1'b0;
      tx_hot_reset_q  <= 1'b0;
      tx_disable_q    <= 1'b0;
      accept_dll_tlp_q <= 1'b0;
      in_detect_q     <= 1'b1;
      os_req_q        <= RIVET_MAC_OS_NONE;
      os_req_valid_q  <= 1'b0;
    end else begin
      state_q         <= state_d;
      lane_en_q       <= lane_en_d;
      detect_map_q    <= detect_map_d;
      detect_seen_q   <= detect_seen_d;
      detect_prev_q   <= detect_prev_d;
      detect_pass_q   <= detect_pass_d;
      detect_wait_q   <= detect_wait_d;
      link_num_q      <= link_num_d;
      lane_num_q      <= lane_num_d;
      link_pad_q      <= link_pad_d;
      lane_pad_q      <= lane_pad_d;
      rxpolarity_q    <= rxpolarity_d;
      rx_seen_q       <= rx_seen_d;
      link_up_q       <= link_up_d;
      idle_to_rlock_q <= idle_to_rlock_d;
      idle_rx_ok_q    <= idle_rx_ok_d;
      remote_rate_q   <= remote_rate_d;
      remote_nfts_q   <= remote_nfts_d;
      rate_q          <= rate_d;
      speed_ei_q      <= speed_ei_d;
      exit_eios_q     <= exit_eios_d;
      phy_ack_q       <= phy_ack_d;
      lane_rev_q      <= lane_rev_d;
      speed_chg_done_q <= speed_chg_done_d;
      spd_same_q       <= spd_same_d;
      spd_fail_q       <= spd_fail_d;
      dq_hold_q        <= dq_hold_d;
      dq_p0_q          <= dq_p0_d;
      dq_ack_q         <= dq_ack_d;
      wake_q           <= wake_d;
      dis_rx_ei_q      <= dis_rx_ei_d;
      dis_ts_q         <= dis_ts_d;
      lb_rx_q          <= lb_rx_d;
      if (state_q == RIVET_LTSSM_L0) rate_l0_q <= rate_q;
      eq_req_q        <= eq_req_d;
      eq_ap_q         <= eq_ap_d;
      eq_ok_q         <= (state_d == RIVET_LTSSM_DETECT_QUIET) ? 2'b00 : eq_ok_d;
      l0s_exit_q      <= l0s_exit_d;
      l23_q           <= l23_d;
      l1_pm_q         <= l1_pm_d;
      rec_pend_q      <= (state_d == RIVET_LTSSM_L0) && rec_pend_d;
      l1_rx_ei_q      <= l1_rx_ei_d;
      tx_hot_reset_q  <= tx_hot_reset_d;
      tx_disable_q    <= tx_disable_d;
      accept_dll_tlp_q <= (state_d == RIVET_LTSSM_L0);
      os_req_q        <= os_req_d;
      os_req_valid_q  <= (os_req_d != RIVET_MAC_OS_NONE);
      in_detect_q     <= (state_d == RIVET_LTSSM_DETECT_QUIET) ||
                         (state_d == RIVET_LTSSM_DETECT_ACTIVE);
    end
  end

  // ---------------------------------------------------------------------------
  // Outputs
  // ---------------------------------------------------------------------------
  logic in_detect;
  assign in_detect        = in_detect_q;
  assign accept_dll_tlp_o = accept_dll_tlp_q;
  // From registers only: tx_pkt_busy_i depends on it through the MAC.
  assign tx_pkt_hold_o    = (state_q == RIVET_LTSSM_L0) &&
                            (rec_pend_q || aspm_l1_req_i || pm_enter_l1_i || pm_enter_l23_i);

  assign ltssm_state_o  = state_q;
  assign link_up_o      = link_up_q;
  assign lane_en_o      = lane_en_q;

  // Transmitter is in Electrical Idle through Detect, unused Lanes, and
  // Recovery.Speed after EIOS (PIPE rate-change window).
  assign txelecidle_o = (in_detect || (state_q == RIVET_LTSSM_LOOPBACK_EXIT)) ? {LANES{1'b1}}
                      : (speed_ei_q ? {LANES{1'b1}} : ~lane_en_q);
  assign loopback_o   = (state_q == RIVET_LTSSM_LOOPBACK_ACTIVE);
  assign rxpolarity_o = rxpolarity_q;

  assign rate_o             = rate_q;
  assign negotiated_speed_o = (rate_q == RIVET_PIPE_RATE_GEN2) ? 2'b01 : 2'b00;

  assign tx_link_num_o   = link_num_q;
  assign tx_lane_num_o   = lane_pad_q ? default_lane_num : lane_num_q;
  assign tx_link_pad_o   = link_pad_q;
  assign tx_lane_pad_o   = lane_pad_q;
  assign tx_n_fts_o      = N_FTS_ADV;
  assign tx_rate_id_o    = ((GEN >= 4 && SPEED_CHANGE_EN) ? RIVET_TS_RATE_GEN4 :
                             (GEN >= 3 && SPEED_CHANGE_EN) ? RIVET_TS_RATE_GEN3 :
                             (GEN >= 2 && SPEED_CHANGE_EN) ? RIVET_TS_RATE_GEN2
                                                         : RIVET_TS_RATE_GEN1)
                           | (((want_speed_chg || want_downshift || want_gen3 ||
                               want_gen4) && in_rec_ts)
                              ? (8'h01 << RIVET_TS_RATE_SPEED_CHANGE_BIT) : 8'h00);
  assign eq_apply_o     = eq_ap_d && !eq_ap_q;
  // tx_train_ctrl_o driven in next-state comb (Hot Reset bit).

  assign remote_rate_id_o = remote_rate_q;
  assign remote_n_fts_o   = remote_nfts_q;
  assign lane_reversed_o  = lane_rev_q;

  always_comb begin
    negotiated_width_o = '0;
    for (int unsigned l = 0; l < LANES; l++) begin
      if (lane_en_q[l]) negotiated_width_o = negotiated_width_o + 3'd1;
    end
  end

  // Reserved for later multi-lane refinements.
  logic _unused_ok;
  assign _unused_ok = ts2_pad_all_i ^ ts1_link_all_i ^ ts1_lane_any_i ^
                      (|ts1_lane_lanes_i);

endmodule : rivet_ltssm

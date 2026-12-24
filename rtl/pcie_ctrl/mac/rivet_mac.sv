// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// MAC layer wrapper: LTSSM + OS TX/RX + PIPE adapter (pclk domain).

module rivet_mac #(
  parameter int unsigned MODE            = 0,
  parameter int unsigned GEN             = 2,
  parameter bit          SPEED_CHANGE_EN = 1'b1,
  parameter int unsigned LANES           = 1,
  parameter int unsigned PIPE_DATA_WIDTH = 16,
  // Simulation knobs: divide every LTSSM timeout and shrink the Polling.Active
  // TS1 quota. Defaults are the silicon values.
  parameter int unsigned LTSSM_TIMER_SCALE = 1,
  parameter int unsigned N_TS1_POLLING     = rivet_pkg::RIVET_N_TS1_POLLING
) (
  input  logic pclk_i,
  input  logic rst_ni,

  // DLL <-> MAC (payload + sideband) — open for DLL stub
  input  rivet_pkg::rivet_dll_mac_tx_beat_t dll_tx_beat_i,
  input  logic                              dll_tx_valid_i,
  output logic                              dll_tx_ready_o,
  output rivet_pkg::rivet_dll_mac_rx_beat_t dll_rx_beat_o,
  output logic                              dll_rx_valid_o,
  input  logic                              dll_rx_ready_i,
  output rivet_pkg::rivet_mac_dll_sb_t      mac_to_dll_sb_o,
  input  rivet_pkg::rivet_dll_mac_sb_t      dll_to_mac_sb_i,

  output rivet_pkg::rivet_ltssm_state_e ltssm_state_o,
  output logic                          link_up_o,

  // Flat PIPE (PG239-aligned)
  output logic [PIPE_DATA_WIDTH*LANES-1:0] pipe_txdata_o,
  output logic [2*LANES-1:0]               pipe_txdatak_o,
  output logic [LANES-1:0]                 pipe_txdata_valid_o,
  output logic [LANES-1:0]                 pipe_txstart_block_o,
  output logic [2*LANES-1:0]               pipe_txsync_header_o,
  input  logic [PIPE_DATA_WIDTH*LANES-1:0] pipe_rxdata_i,
  input  logic [2*LANES-1:0]               pipe_rxdatak_i,
  input  logic [LANES-1:0]                 pipe_rxdata_valid_i,
  input  logic [2*LANES-1:0]               pipe_rxstart_block_i,
  input  logic [2*LANES-1:0]               pipe_rxsync_header_i,
  output logic                             pipe_txdetectrx_o,
  output logic [LANES-1:0]                 pipe_txelecidle_o,
  output logic [LANES-1:0]                 pipe_txcompliance_o,
  output logic [LANES-1:0]                 pipe_rxpolarity_o,
  output logic [1:0]                       pipe_powerdown_o,
  output logic [2:0]                       pipe_rate_o,
  input  logic [LANES-1:0]                 pipe_rxvalid_i,
  input  logic [LANES-1:0]                 pipe_phystatus_i,
  input  logic [LANES-1:0]                 pipe_phystatus_rst_i,
  input  logic [LANES-1:0]                 pipe_rxelecidle_i,
  input  logic [3*LANES-1:0]               pipe_rxstatus_i,
  output logic [2:0]                       pipe_txmargin_o,
  output logic                             pipe_txswing_o,
  output logic                             pipe_txdeemph_o,
  output logic [2*LANES-1:0]               pipe_txeq_ctrl_o,
  output logic [4*LANES-1:0]               pipe_txeq_preset_o,
  output logic [6*LANES-1:0]               pipe_txeq_coeff_o,
  input  logic [5:0]                       pipe_txeq_fs_i,
  input  logic [5:0]                       pipe_txeq_lf_i,
  input  logic [18*LANES-1:0]              pipe_txeq_new_coeff_i,
  input  logic [LANES-1:0]                 pipe_txeq_done_i,
  output logic [2*LANES-1:0]               pipe_rxeq_ctrl_o,
  output logic [4*LANES-1:0]               pipe_rxeq_txpreset_o,
  input  logic [LANES-1:0]                 pipe_rxeq_preset_sel_i,
  input  logic [18*LANES-1:0]              pipe_rxeq_new_txcoeff_i,
  input  logic [LANES-1:0]                 pipe_rxeq_adapt_done_i,
  input  logic [LANES-1:0]                 pipe_rxeq_done_i,
  // Link Control Extended Synch: 1024 TS1s in Recovery.RcvrLock (4.2.6.4.1).
  input  logic                             ext_synch_i = 1'b0,
  // The DLL's PM handshake is done: enter L1 or L2/L3 Ready (5.3.2).
  input  logic                             pm_enter_l1_i = 1'b0,
  input  logic                             pm_enter_l23_i = 1'b0,
  output logic                             pipe_as_mac_in_detect_o,
  output logic                             pipe_as_cdr_hold_req_o,
  output logic                             pipe_as_mac_in_L0_o,
  output logic [1:0]                       pipe_cfg_rx_pm_state_o,
  // An RxStatus Receiver Error on an enabled Lane this cycle
  output logic                             rx_err_o
);

  import rivet_pkg::*;

  logic                    txdetectrx;
  logic [LANES-1:0]        txelecidle;
  logic [LANES-1:0]        rxpolarity;
  logic [1:0]              powerdown;
  logic [2:0]              rate;
  logic                    as_mac_in_detect;
  logic                    as_cdr_hold_req;
  logic                    as_mac_in_L0;

  logic [PIPE_DATA_WIDTH*LANES-1:0] sym_tx_data;
  logic [2*LANES-1:0]               sym_tx_datak;
  logic [2*LANES-1:0]               sym_tx_os_d;
  logic                             sym_tx_valid;
  logic                             sym_tx_blk_start;
  logic                             sym_tx_pause;
  logic [PIPE_DATA_WIDTH*LANES-1:0] scr_tx_data;
  logic [2*LANES-1:0]               scr_tx_datak;
  logic                             scr_tx_valid;
  logic                             scr_tx_os;
  logic                             scr_tx_blk_start;
  logic [PIPE_DATA_WIDTH*LANES-1:0] sym_rx_data_raw;
  logic [2*LANES-1:0]               sym_rx_datak_raw;
  logic [LANES-1:0]                 sym_rx_valid_raw;
  logic [LANES-1:0]                 sym_rx_os_raw;
  logic [LANES-1:0]                 sym_rx_start_raw;
  logic [PIPE_DATA_WIDTH*LANES-1:0] dsk_rx_data;
  logic [2*LANES-1:0]               dsk_rx_datak;
  logic [LANES-1:0]                 dsk_rx_valid;
  logic [LANES-1:0]                 dsk_rx_os;
  logic [LANES-1:0]                 dsk_rx_start;
  logic [LANES-1:0]                 map_rx_os;
  logic [LANES-1:0]                 map_rx_start;
  logic [LANES-1:0]                 map_rx_os_q;
  logic [LANES-1:0]                 map_rx_start_q;
  logic [LANES-1:0]                 dscr_os;
  logic [LANES-1:0]                 dscr_start;
  logic [PIPE_DATA_WIDTH*LANES-1:0] sym_rx_data;
  logic [2*LANES-1:0]               sym_rx_datak;
  logic [LANES-1:0]                 sym_rx_valid;
  logic [3*LANES-1:0]               rxstatus;

  logic [LANES-1:0] phystatus;
  logic [LANES-1:0] phystatus_rst;
  logic [LANES-1:0] rxelecidle;
  logic [LANES-1:0] rxvalid;
  logic [LANES-1:0] rx_detected;

  rivet_mac_os_type_e os_req;
  logic               os_req_valid;
  logic               os_cnt_clr;
  logic               capture_clr;
  logic [LANES-1:0]   lane_en;
  logic [7:0]         tx_link_num;
  logic [8*LANES-1:0] tx_lane_num;
  logic               tx_link_pad;
  logic               tx_lane_pad;
  logic [7:0]         tx_n_fts;
  logic [7:0]         tx_rate_id;
  logic [7:0]         tx_train_ctrl;
  logic [11:0]        os_sent_cnt;

  logic               ts1_pad_all,  ts1_pad_any;
  logic               ts2_pad_all,  ts2_pad_any;
  logic               ts1_link_all, ts1_link_any;
  logic               ts1_lane_all, ts1_lane_any;
  logic               ts2_cfg_all,  ts2_cfg_any;
  logic               ts_lock_all;
  logic               idle_all,     idle_any, idle_sym_any;
  logic               ts_rx_any;
  logic [LANES-1:0]   ts1_link_lanes, ts1_lane_lanes;
  logic [7:0]         rx_link_num;
  logic [8*LANES-1:0] rx_lane_num;
  logic [7:0]         rx_n_fts;
  logic [7:0]         rx_rate_id;
  logic [7:0]         rx_train_ctrl;
  logic [LANES-1:0]    rx_ts1_eq_vld, rx_ts1_eq_break;
  logic [32*LANES-1:0] rx_ts1_eq, tx_ts1_eq;
  logic [LANES-1:0]    rx_eq_preset_vld;
  logic [4*LANES-1:0]  rx_eq_preset;
  logic [3:0]          eq_ec_all;
  logic                eq_apply, eq_ready, eq_done;
  logic [LANES-1:0][4:0] map_phys;
  logic               rx_lane_num_changed;
  logic [LANES-1:0]   polarity_inverted;
  logic               deskew_done;
  logic               rx_err;
  assign rx_err_o = rx_err;

  logic [2:0]         negotiated_width;
  logic [1:0]         negotiated_speed;
  logic               accept_dll_tlp;
  logic               tx_pkt_busy;
  logic               tx_pkt_hold;
  logic [7:0]         remote_rate_id;
  logic [7:0]         remote_n_fts;
  logic               lane_reversed;

  // Tied off in the product path. UVM and the PG213 RC board force these
  // nets hierarchically. Downstream Hot Reset / Link Disable use the same hook.
  logic               aspm_l0s_req;
  logic               aspm_l1_req;
  logic               hot_reset_req;
  logic               link_disable_req;
  assign aspm_l0s_req     = 1'b0;
  assign aspm_l1_req      = 1'b0;
  assign hot_reset_req    = 1'b0;
  assign link_disable_req = 1'b0;
  // PIPE margin message. Tied off here; the testbench forces the net the same
  // way it forces Hot Reset.
  logic [7:0]         margin_msg;
  assign margin_msg = 8'h00;

  logic [PIPE_DATA_WIDTH*LANES-1:0] map_tx_data;
  logic [2*LANES-1:0]               map_tx_datak;
  logic                             map_tx_valid;
  // Loopback slave: the raw received symbols (before deskew and descramble)
  // go back out unchanged (4.2.6.10.2). The select stays on through the TX
  // Electrical Idle delay, so the echo runs until the transmitter idles.
  logic                             lb_active, lb_d1, lb_d2, lb_d3, lb_sel;
  logic [PIPE_DATA_WIDTH*LANES-1:0] lb_tx_data, pipe_sym_tx_data;
  logic [2*LANES-1:0]               lb_tx_datak, pipe_sym_tx_datak;
  logic                             pipe_sym_tx_valid;
  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      lb_d1       <= 1'b0;
      lb_d2       <= 1'b0;
      lb_d3       <= 1'b0;
      lb_tx_data  <= '0;
      lb_tx_datak <= '0;
    end else begin
      lb_d1       <= lb_active;
      lb_d2       <= lb_d1;
      lb_d3       <= lb_d2;
      lb_tx_data  <= sym_rx_data_raw;
      lb_tx_datak <= sym_rx_datak_raw;
    end
  end
  assign lb_sel            = lb_d1 || lb_d2 || lb_d3;
  assign pipe_sym_tx_data  = lb_sel ? lb_tx_data  : map_tx_data;
  assign pipe_sym_tx_datak = lb_sel ? lb_tx_datak : map_tx_datak;
  assign pipe_sym_tx_valid = lb_sel ? 1'b1        : map_tx_valid;
  logic [PIPE_DATA_WIDTH*LANES-1:0] map_rx_data;
  logic [2*LANES-1:0]               map_rx_datak;
  logic [LANES-1:0]                 map_rx_valid;
  // One pclk after the lane map, so GT RXDATA and the remap mux are not
  // in the same cycle as the descrambler. os_rx uses lane_en delayed to
  // match the descrambler's registered symbol bus.
  logic [PIPE_DATA_WIDTH*LANES-1:0] map_rx_data_q;
  logic [2*LANES-1:0]               map_rx_datak_q;
  logic [LANES-1:0]                 map_rx_valid_q;
  logic [LANES-1:0]                 lane_en_d;
  logic [LANES-1:0]                 lane_en_d2;
  logic                             lane_rev_d;
  logic                             lane_rev_d2;
  logic [3*LANES-1:0]               rxstatus_d;
  logic [3*LANES-1:0]               rxstatus_d2;

  // Delay TX PIPE control signals by 2 cycles (os_tx reg + scrambler reg)
  // so they reach u_pipe_adapter phase-aligned with map_tx_data.
  logic                             txdetectrx_d1, txdetectrx_d2;
  logic [LANES-1:0]                 txelecidle_d1, txelecidle_d2;
  // Electrical Idle starts one cycle after the data it follows: the PHY
  // does not send TxData while TxElecIdle is high, so the last EIOS word must
  // go out first (4.2.4.2). It ends with the data. TxDetectRx follows the
  // same rise, so it is never high without Electrical Idle (that is loopback).
  logic [LANES-1:0]                 txelecidle_d3, txelecidle_pipe;
  logic                             txdetectrx_d3, txdetectrx_pipe;
  // 8b/10b only: at 128b/130b the EIOS is a whole block and the next cycle
  // would start another.
  wire ei_late = !rivet_pkg::rivet_pipe_block_rate(rate_d2);
  assign txelecidle_pipe = txelecidle_d2 & (ei_late ? txelecidle_d3 : txelecidle_d2);
  assign txdetectrx_pipe = txdetectrx_d2 & txdetectrx_d3;
  logic [LANES-1:0]                 rxpolarity_d1, rxpolarity_d2;
  logic [1:0]                       powerdown_d1,  powerdown_d2;
  // A low-power state starts together with Electrical Idle, not a cycle before.
  logic [1:0]                       powerdown_d3,  powerdown_pipe;
  assign powerdown_pipe = (ei_late && (powerdown_d3 == RIVET_PIPE_P0)) ? RIVET_PIPE_P0
                                                                       : powerdown_d2;
  logic [2:0]                       rate_d1,       rate_d2;
  logic                             as_detect_d1,  as_detect_d2;
  logic                             as_cdr_d1,     as_cdr_d2;
  logic                             as_l0_d1,      as_l0_d2;

  rivet_ltssm #(
    .MODE               (MODE),
    .GEN                (GEN),
    .SPEED_CHANGE_EN    (SPEED_CHANGE_EN),
    .LANES              (LANES),
    .T_DETECT_QUIET_CYC (rivet_scale_cyc(RIVET_T_12MS_CYC, LTSSM_TIMER_SCALE)),
    .T_DETECT_RETRY_CYC (rivet_scale_cyc(RIVET_T_12MS_CYC, LTSSM_TIMER_SCALE)),
    .T_DETECT_RATE_CYC  (rivet_scale_cyc(RIVET_T_1MS_CYC,  LTSSM_TIMER_SCALE)),
    .T_POLL_ACTIVE_CYC  (rivet_scale_cyc(RIVET_T_24MS_CYC, LTSSM_TIMER_SCALE)),
    .T_POLL_CFG_CYC     (rivet_scale_cyc(RIVET_T_48MS_CYC, LTSSM_TIMER_SCALE)),
    .T_CONFIG_CYC       (rivet_scale_cyc(RIVET_T_24MS_CYC, LTSSM_TIMER_SCALE)),
    .T_CFG_COMPLETE_CYC (rivet_scale_cyc(RIVET_T_2MS_CYC,  LTSSM_TIMER_SCALE)),
    .T_CFG_IDLE_CYC     (rivet_scale_cyc(RIVET_T_2MS_CYC,  LTSSM_TIMER_SCALE)),
    .T_RCVRLOCK_CYC     (rivet_scale_cyc(RIVET_T_24MS_CYC, LTSSM_TIMER_SCALE)),
    .T_EQ_4MS_CYC       (rivet_scale_cyc(4 * RIVET_T_2MS_CYC, LTSSM_TIMER_SCALE)),
    .T_HOT_RESET_CYC    (rivet_scale_cyc(RIVET_T_2MS_CYC,  LTSSM_TIMER_SCALE)),
    .T_DISABLED_CYC     (rivet_scale_cyc(RIVET_T_2MS_CYC,  LTSSM_TIMER_SCALE)),
    .N_TS1_POLLING      (N_TS1_POLLING)
  ) u_ltssm (
    .pclk_i               (pclk_i),
    .rst_ni               (rst_ni),
    .phystatus_i          (phystatus),
    .rx_detected_i        (rx_detected),
    .rxelecidle_i         (rxelecidle),
    .rxvalid_i            (rxvalid),
    .ts1_pad_all_i        (ts1_pad_all),
    .ts1_pad_any_i        (ts1_pad_any),
    .ts2_pad_all_i        (ts2_pad_all),
    .ts2_pad_any_i        (ts2_pad_any),
    .ts1_link_all_i       (ts1_link_all),
    .ts1_link_any_i       (ts1_link_any),
    .ts1_lane_all_i       (ts1_lane_all),
    .ts1_lane_any_i       (ts1_lane_any),
    .ts2_cfg_all_i        (ts2_cfg_all),
    .ts_lock_all_i        (ts_lock_all),
    .ts2_cfg_any_i        (ts2_cfg_any),
    .idle_all_i           (idle_all),
    .idle_any_i           (idle_any),
    .idle_sym_any_i       (idle_sym_any),
    .ts_rx_any_i          (ts_rx_any),
    .ts1_link_lanes_i     (ts1_link_lanes),
    .ts1_lane_lanes_i     (ts1_lane_lanes),
    .rx_link_num_i        (rx_link_num),
    .rx_lane_num_i        (rx_lane_num),
    .rx_rate_id_i         (rx_rate_id),
    .rx_train_ctrl_i      (rx_train_ctrl),
    .rx_n_fts_i           (rx_n_fts),
    .polarity_inverted_i  (polarity_inverted),
    .deskew_done_i        (deskew_done),
    .rx_err_i             (rx_err),
    .nak_storm_i          (dll_to_mac_sb_i.nak_storm),
    .aspm_l0s_req_i       (aspm_l0s_req),
    .aspm_l1_req_i        (aspm_l1_req),
    .ext_synch_i          (ext_synch_i),
    .pm_enter_l1_i        (pm_enter_l1_i),
    .pm_enter_l23_i       (pm_enter_l23_i),
    .hot_reset_req_i      (hot_reset_req),
    .link_disable_req_i   (link_disable_req),
    .eq_ec_i              (eq_ec_all),
    .eq_ready_i           (eq_ready),
    .eq_done_i            (eq_done),
    .eq_ts2_i             (|rx_eq_preset_vld),
    .eq_apply_o           (eq_apply),
    .os_req_o             (os_req),
    .os_req_valid_o       (os_req_valid),
    .os_cnt_clr_o         (os_cnt_clr),
    .tx_link_num_o        (tx_link_num),
    .tx_lane_num_o        (tx_lane_num),
    .tx_link_pad_o        (tx_link_pad),
    .tx_lane_pad_o        (tx_lane_pad),
    .tx_n_fts_o           (tx_n_fts),
    .tx_rate_id_o         (tx_rate_id),
    .tx_train_ctrl_o      (tx_train_ctrl),
    .os_sent_cnt_i        (os_sent_cnt),
    .capture_clr_o        (capture_clr),
    .lane_en_o            (lane_en),
    .txdetectrx_o         (txdetectrx),
    .txelecidle_o         (txelecidle),
    .loopback_o           (lb_active),
    .rxpolarity_o         (rxpolarity),
    .powerdown_o          (powerdown),
    .rate_o               (rate),
    .as_mac_in_detect_o   (as_mac_in_detect),
    .as_cdr_hold_req_o    (as_cdr_hold_req),
    .as_mac_in_L0_o       (as_mac_in_L0),
    .ltssm_state_o        (ltssm_state_o),
    .link_up_o            (link_up_o),
    .negotiated_width_o   (negotiated_width),
    .negotiated_speed_o   (negotiated_speed),
    .accept_dll_tlp_o     (accept_dll_tlp),
    .tx_pkt_busy_i        (tx_pkt_busy),
    .tx_pkt_hold_o        (tx_pkt_hold),
    .remote_rate_id_o     (remote_rate_id),
    .remote_n_fts_o       (remote_n_fts),
    .lane_reversed_o      (lane_reversed)
  );

  rivet_mac_os_tx #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH)
  ) u_os_tx (
    .pclk_i          (pclk_i),
    .rst_ni          (rst_ni),
    .flush_i         (!link_up_o),
    .os_req_i        (os_req),
    .os_req_valid_i  (os_req_valid),
    .os_cnt_clr_i    (os_cnt_clr),
    .lane_en_i       (lane_en),
    .pkt_en_i        (accept_dll_tlp),
    .pkt_busy_o      (tx_pkt_busy),
    .pkt_hold_i      (tx_pkt_hold),
    .tx_link_num_i   (tx_link_num),
    .tx_lane_num_i   (tx_lane_num),
    .tx_link_pad_i   (tx_link_pad),
    .tx_lane_pad_i   (tx_lane_pad),
    .tx_n_fts_i      (tx_n_fts),
    .tx_rate_id_i    (tx_rate_id),
    .rate_i          (rate),
    .tx_train_ctrl_i (tx_train_ctrl),
    .tx_ts1_eq_i     (tx_ts1_eq),
    .dll_tx_beat_i   (dll_tx_beat_i),
    .dll_tx_valid_i  (dll_tx_valid_i),
    .dll_tx_ready_o  (dll_tx_ready_o),
    .sym_data_o      (sym_tx_data),
    .sym_datak_o     (sym_tx_datak),
    .sym_os_d_o      (sym_tx_os_d),
    .sym_valid_o     (sym_tx_valid),
    .sym_blk_start_o (sym_tx_blk_start),
    .sym_pause_o     (sym_tx_pause),
    .os_sent_cnt_o   (os_sent_cnt)
  );

  rivet_mac_scrambler #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH)
  ) u_scrambler (
    .pclk_i      (pclk_i),
    .rst_ni      (rst_ni),
    .data_i      (sym_tx_data),
    .datak_i     (sym_tx_datak),
    .os_d_i      (sym_tx_os_d),
    .rate_i      (rate_d1),
    .valid_i     (sym_tx_valid),
    .blk_start_i (sym_tx_blk_start),
    .pause_i     (sym_tx_pause),
    .lane_en_i   (lane_en_d),
    .data_o      (scr_tx_data),
    .datak_o     (scr_tx_datak),
    .valid_o     (scr_tx_valid),
    .os_o        (scr_tx_os),
    .blk_start_o (scr_tx_blk_start)
  );

  // Logical ↔ physical remap after reverse is adopted (TX after scramble, RX
  // before descramble). Identity when lane_reversed=0.
  // Gen1/Gen2 lane-to-lane deskew on the received symbols.
  rivet_mac_rx_deskew #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH)
  ) u_rx_deskew (
    .pclk_i   (pclk_i),
    .rst_ni   (rst_ni),
    .rate_i   (rate_d2),
    .data_i   (sym_rx_data_raw),
    .datak_i  (sym_rx_datak_raw),
    .valid_i  (sym_rx_valid_raw),
    .os_i     (sym_rx_os_raw),
    .start_i  (sym_rx_start_raw),
    .data_o   (dsk_rx_data),
    .datak_o  (dsk_rx_datak),
    .valid_o  (dsk_rx_valid),
    .os_o     (dsk_rx_os),
    .start_o  (dsk_rx_start),
    .locked_o ()
  );

  rivet_mac_lane_map #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH)
  ) u_lane_map (
    .reverse_i  (lane_rev_d2),
    .lane_en_i  (lane_en_d2),
    .tx_data_i  (scr_tx_data),
    .tx_datak_i (scr_tx_datak),
    .tx_valid_i (scr_tx_valid),
    .tx_data_o  (map_tx_data),
    .tx_datak_o (map_tx_datak),
    .tx_valid_o (map_tx_valid),
    .rx_data_i  (dsk_rx_data),
    .rx_datak_i (dsk_rx_datak),
    .rx_valid_i (dsk_rx_valid),
    .rx_os_i    (dsk_rx_os),
    .rx_start_i (dsk_rx_start),
    .rx_data_o  (map_rx_data),
    .rx_datak_o (map_rx_datak),
    .rx_valid_o (map_rx_valid),
    .rx_os_o    (map_rx_os),
    .rx_start_o (map_rx_start),
    .map_phys_o (map_phys)
  );

  always_ff @(posedge pclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      map_rx_data_q  <= '0;
      map_rx_datak_q <= '0;
      map_rx_valid_q <= '0;
      map_rx_os_q    <= '0;
      map_rx_start_q <= '0;
      lane_en_d      <= {LANES{1'b1}};
      lane_en_d2     <= {LANES{1'b1}};
      lane_rev_d     <= 1'b0;
      lane_rev_d2    <= 1'b0;
      rxstatus_d     <= '0;
      rxstatus_d2    <= '0;
      txdetectrx_d1  <= 1'b0;
      txdetectrx_d2  <= 1'b0;
      txdetectrx_d3  <= 1'b0;
      txelecidle_d1  <= {LANES{1'b1}};
      txelecidle_d2  <= {LANES{1'b1}};
      txelecidle_d3  <= {LANES{1'b1}};
      rxpolarity_d1  <= '0;
      rxpolarity_d2  <= '0;
      powerdown_d1   <= RIVET_PIPE_P1;
      powerdown_d2   <= RIVET_PIPE_P1;
      powerdown_d3   <= RIVET_PIPE_P1;
      rate_d1        <= RIVET_PIPE_RATE_GEN1;
      rate_d2        <= RIVET_PIPE_RATE_GEN1;
      as_detect_d1   <= 1'b1;
      as_detect_d2   <= 1'b1;
      as_cdr_d1      <= 1'b0;
      as_cdr_d2      <= 1'b0;
      as_l0_d1       <= 1'b0;
      as_l0_d2       <= 1'b0;
    end else begin
      map_rx_data_q  <= map_rx_data;
      map_rx_datak_q <= map_rx_datak;
      map_rx_valid_q <= map_rx_valid;
      map_rx_os_q    <= map_rx_os;
      map_rx_start_q <= map_rx_start;
      lane_en_d      <= lane_en;
      lane_en_d2     <= lane_en_d;
      lane_rev_d     <= lane_reversed;
      lane_rev_d2    <= lane_rev_d;
      rxstatus_d     <= rxstatus;
      rxstatus_d2    <= rxstatus_d;
      txdetectrx_d1  <= txdetectrx;
      txdetectrx_d2  <= txdetectrx_d1;
      txdetectrx_d3  <= txdetectrx_d2;
      txelecidle_d1  <= txelecidle;
      txelecidle_d2  <= txelecidle_d1;
      txelecidle_d3  <= txelecidle_d2;
      rxpolarity_d1  <= rxpolarity;
      rxpolarity_d2  <= rxpolarity_d1;
      powerdown_d1   <= powerdown;
      powerdown_d2   <= powerdown_d1;
      powerdown_d3   <= powerdown_d2;
      rate_d1        <= rate;
      rate_d2        <= rate_d1;
      as_detect_d1   <= as_mac_in_detect;
      as_detect_d2   <= as_detect_d1;
      as_cdr_d1      <= as_cdr_hold_req;
      as_cdr_d2      <= as_cdr_d1;
      as_l0_d1       <= as_mac_in_L0;
      as_l0_d2       <= as_l0_d1;
    end
  end

  rivet_mac_descrambler #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH)
  ) u_descrambler (
    .pclk_i    (pclk_i),
    .rst_ni    (rst_ni),
    .data_i    (map_rx_data_q),
    .datak_i   (map_rx_datak_q),
    .rate_i         (rate),
    .valid_i        (map_rx_valid_q),
    .lane_en_i      (lane_en_d),
    .os_block_i     (map_rx_os_q),
    .block_start_i  (map_rx_start_q),
    .data_o         (sym_rx_data),
    .datak_o        (sym_rx_datak),
    .valid_o        (sym_rx_valid),
    .os_block_o     (dscr_os),
    .block_start_o  (dscr_start)
  );

  rivet_mac_os_rx #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH)
  ) u_os_rx (
    .pclk_i                (pclk_i),
    .rst_ni                (rst_ni),
    .sym_data_i            (sym_rx_data),
    .sym_datak_i           (sym_rx_datak),
    .rate_i                (rate),
    .sym_valid_i           (sym_rx_valid),
    .os_block_i            (dscr_os),
    .block_start_i         (dscr_start),
    .rxstatus_i            (rxstatus_d2),
    .lane_en_i             (lane_en_d2),
    .capture_clr_i         (capture_clr),
    .ts1_pad_all_o         (ts1_pad_all),
    .ts1_pad_any_o         (ts1_pad_any),
    .ts2_pad_all_o         (ts2_pad_all),
    .ts2_pad_any_o         (ts2_pad_any),
    .ts1_link_all_o        (ts1_link_all),
    .ts1_link_any_o        (ts1_link_any),
    .ts1_lane_all_o        (ts1_lane_all),
    .ts1_lane_any_o        (ts1_lane_any),
    .ts2_cfg_all_o         (ts2_cfg_all),
    .ts_lock_all_o         (ts_lock_all),
    .ts2_cfg_any_o         (ts2_cfg_any),
    .idle_all_o            (idle_all),
    .idle_any_o            (idle_any),
    .idle_sym_any_o        (idle_sym_any),
    .ts_rx_any_o           (ts_rx_any),
    .ts1_link_lanes_o      (ts1_link_lanes),
    .ts1_lane_lanes_o      (ts1_lane_lanes),
    .rx_link_num_o         (rx_link_num),
    .rx_lane_num_o         (rx_lane_num),
    .rx_n_fts_o            (rx_n_fts),
    .rx_rate_id_o          (rx_rate_id),
    .rx_train_ctrl_o       (rx_train_ctrl),
    .rx_ts1_eq_vld_o       (rx_ts1_eq_vld),
    .rx_ts1_eq_break_o     (rx_ts1_eq_break),
    .rx_ts1_eq_o           (rx_ts1_eq),
    .rx_eq_preset_vld_o    (rx_eq_preset_vld),
    .rx_eq_preset_o        (rx_eq_preset),
    .rx_lane_num_changed_o (rx_lane_num_changed),
    .polarity_inverted_o   (polarity_inverted),
    .deskew_done_o         (deskew_done),
    .rx_err_o              (rx_err),
    .dll_rx_beat_o         (dll_rx_beat_o),
    .dll_rx_valid_o        (dll_rx_valid_o),
    .dll_rx_ready_i        (dll_rx_ready_i)
  );

  // Equalization fields of the TS1s and the PHY's equalization ports.
  if (GEN >= 3) begin : g_eq
    rivet_mac_eq #(
      .MODE  (MODE),
      .LANES (LANES)
    ) u_eq (
      .pclk_i                (pclk_i),
      .rst_ni                (rst_ni),
      .state_i               (ltssm_state_o),
      .clr_i                 (capture_clr),
      .lane_en_i             (lane_en),
      .apply_i               (eq_apply),
      .ready_o               (eq_ready),
      .ec_all_o              (eq_ec_all),
      .done_o                (eq_done),
      .rx_ts1_i              (rx_ts1_eq_vld),
      .rx_break_i            (rx_ts1_eq_break),
      .rx_eq_i               (rx_ts1_eq),
      .preset_vld_i          (rx_eq_preset_vld),
      .preset_i              (rx_eq_preset),
      .tx_eq_o               (tx_ts1_eq),
      .map_phys_i            (map_phys),
      .pipe_txeq_ctrl_o      (pipe_txeq_ctrl_o),
      .pipe_txeq_preset_o    (pipe_txeq_preset_o),
      .pipe_txeq_coeff_o     (pipe_txeq_coeff_o),
      .pipe_txeq_fs_i        (pipe_txeq_fs_i),
      .pipe_txeq_lf_i        (pipe_txeq_lf_i),
      .pipe_txeq_new_coeff_i (pipe_txeq_new_coeff_i),
      .pipe_txeq_done_i      (pipe_txeq_done_i),
      .pipe_rxeq_ctrl_o      (pipe_rxeq_ctrl_o),
      .pipe_rxeq_txpreset_o  (pipe_rxeq_txpreset_o),
      .pipe_rxeq_done_i      (pipe_rxeq_done_i)
    );
    // Rivet keeps the partner's preset, so it needs no proposal from the PHY.
    logic _unused_ok;
    assign _unused_ok = (|pipe_rxeq_preset_sel_i) ^ (|pipe_rxeq_new_txcoeff_i) ^
                        (|pipe_rxeq_adapt_done_i);
  end else begin : g_no_eq
    assign eq_ready             = 1'b1;
    assign eq_ec_all            = '0;
    assign eq_done              = 1'b0;
    assign tx_ts1_eq            = '0;
    assign pipe_txeq_ctrl_o     = '0;
    assign pipe_txeq_preset_o   = '0;
    assign pipe_txeq_coeff_o    = '0;
    assign pipe_rxeq_ctrl_o     = '0;
    assign pipe_rxeq_txpreset_o = '0;
    logic _unused_ok;
    assign _unused_ok = (|pipe_txeq_fs_i) ^ (|pipe_txeq_lf_i) ^ (|pipe_txeq_new_coeff_i) ^
                        (|pipe_txeq_done_i) ^ (|pipe_rxeq_preset_sel_i) ^
                        (|pipe_rxeq_new_txcoeff_i) ^ (|pipe_rxeq_adapt_done_i) ^
                        (|pipe_rxeq_done_i) ^ eq_apply ^ (|rx_ts1_eq_vld) ^ (|rx_ts1_eq_break) ^
                        (|rx_ts1_eq) ^ (|rx_eq_preset) ^ (|map_phys);
  end

  rivet_mac_pipe_adapter #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH)
  ) u_pipe_adapter (
    .pclk_i                  (pclk_i),
    .rst_ni                  (rst_ni),
    .sym_tx_data_i           (pipe_sym_tx_data),
    .sym_tx_datak_i          (pipe_sym_tx_datak),
    .sym_tx_valid_i          (pipe_sym_tx_valid),
    .sym_tx_os_i             (scr_tx_os),
    .sym_tx_start_i          (scr_tx_blk_start),
    .txdetectrx_i            (txdetectrx_pipe),
    .txelecidle_i            (txelecidle_pipe),
    .rxpolarity_i            (rxpolarity_d2),
    .powerdown_i             (powerdown_pipe),
    .rate_i                  (rate_d2),
    .as_mac_in_detect_i      (as_detect_d2),
    .as_cdr_hold_req_i       (as_cdr_d2),
    .as_mac_in_L0_i          (as_l0_d2),
    .sym_rx_data_o           (sym_rx_data_raw),
    .sym_rx_datak_o          (sym_rx_datak_raw),
    .sym_rx_valid_o          (sym_rx_valid_raw),
    .sym_rx_os_o             (sym_rx_os_raw),
    .sym_rx_start_o          (sym_rx_start_raw),
    .rxstatus_o              (rxstatus),
    .phystatus_o             (phystatus),
    .phystatus_rst_o         (phystatus_rst),
    .rxelecidle_o            (rxelecidle),
    .rxvalid_o               (rxvalid),
    .rx_detected_o           (rx_detected),
    .pipe_txdata_o           (pipe_txdata_o),
    .pipe_txdatak_o          (pipe_txdatak_o),
    .pipe_txdata_valid_o     (pipe_txdata_valid_o),
    .pipe_txstart_block_o    (pipe_txstart_block_o),
    .pipe_txsync_header_o    (pipe_txsync_header_o),
    .pipe_rxdata_i           (pipe_rxdata_i),
    .pipe_rxdatak_i          (pipe_rxdatak_i),
    .pipe_rxdata_valid_i     (pipe_rxdata_valid_i),
    .pipe_rxstart_block_i    (pipe_rxstart_block_i),
    .pipe_rxsync_header_i    (pipe_rxsync_header_i),
    .pipe_txdetectrx_o       (pipe_txdetectrx_o),
    .pipe_txelecidle_o       (pipe_txelecidle_o),
    .pipe_txcompliance_o     (pipe_txcompliance_o),
    .pipe_rxpolarity_o       (pipe_rxpolarity_o),
    .pipe_powerdown_o        (pipe_powerdown_o),
    .pipe_rate_o             (pipe_rate_o),
    .pipe_rxvalid_i          (pipe_rxvalid_i),
    .pipe_phystatus_i        (pipe_phystatus_i),
    .pipe_phystatus_rst_i    (pipe_phystatus_rst_i),
    .pipe_rxelecidle_i       (pipe_rxelecidle_i),
    .pipe_rxstatus_i         (pipe_rxstatus_i),
    .pipe_txmargin_o         (pipe_txmargin_o),
    .pipe_txswing_o          (pipe_txswing_o),
    .pipe_txdeemph_o         (pipe_txdeemph_o),
    .pipe_margin_msg_i       (margin_msg),
    .pipe_as_mac_in_detect_o (pipe_as_mac_in_detect_o),
    .pipe_as_cdr_hold_req_o  (pipe_as_cdr_hold_req_o),
    .pipe_as_mac_in_L0_o     (pipe_as_mac_in_L0_o),
    .pipe_cfg_rx_pm_state_o  (pipe_cfg_rx_pm_state_o)
  );

  // Sideband toward DLL. Replay stays frozen outside L0.
  always_comb begin
    mac_to_dll_sb_o                  = '0;
    mac_to_dll_sb_o.link_up          = link_up_o;
    mac_to_dll_sb_o.ltssm_state      = ltssm_state_o;
    mac_to_dll_sb_o.negotiated_width = negotiated_width;
    mac_to_dll_sb_o.negotiated_speed = negotiated_speed;
    mac_to_dll_sb_o.accept_dll_tlp   = accept_dll_tlp;
    mac_to_dll_sb_o.replay_freeze    = !accept_dll_tlp;
    mac_to_dll_sb_o.pipe_rate        = rate;
  end

  logic _unused_mac;
  assign _unused_mac = dll_to_mac_sb_i.replay_timer_expired ^
                       dll_to_mac_sb_i.dl_up ^ dll_to_mac_sb_i.tx_idle_req ^
                       (|phystatus_rst) ^ (|rx_train_ctrl) ^
                       rx_lane_num_changed ^ (|remote_rate_id) ^ (|remote_n_fts);

endmodule : rivet_mac

// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Rivet PCIe soft controller — multi-mode (EP / RC / USP / DSP), PIPE boundary.
// User application IF: AXI-ST CQ/CC/RQ/RC + cfg_mgmt (PG213-style). No AXI-Lite.
// Integrates MAC (pclk); TL/DLL stubs remain at this top until layered.

module rivet_pcie_ctrl #(
  parameter int unsigned MODE            = 0,  // rivet_pkg::RIVET_MODE_EP
  parameter int unsigned GEN             = 2,
  parameter bit          SPEED_CHANGE_EN = 1'b1,
  parameter int unsigned LANES           = 1,
  parameter int unsigned AXI_DATA_WIDTH  = 64,
  parameter int unsigned AXI_KEEP_WIDTH  = AXI_DATA_WIDTH / 32,
  parameter int unsigned AXI_CQ_USER_W   = 88,
  parameter int unsigned AXI_CC_USER_W   = 33,
  parameter int unsigned AXI_RQ_USER_W   = 85,
  parameter int unsigned AXI_RC_USER_W   = 75,
  parameter int unsigned PIPE_DATA_WIDTH = 16,
  // Simulation knobs forwarded to the LTSSM (see rivet_mac).
  parameter int unsigned LTSSM_TIMER_SCALE = 1,
  parameter int unsigned N_TS1_POLLING     = rivet_pkg::RIVET_N_TS1_POLLING
) (
  input  logic user_clk,
  input  logic user_resetn,
  input  logic pclk,
  input  logic preset_n,

  // AXI-ST CQ (Completer Request): controller -> user
  output logic [AXI_DATA_WIDTH-1:0]  m_axis_cq_tdata,
  output logic [AXI_KEEP_WIDTH-1:0]  m_axis_cq_tkeep,
  output logic                       m_axis_cq_tlast,
  output logic                       m_axis_cq_tvalid,
  input  logic                       m_axis_cq_tready,
  output logic [AXI_CQ_USER_W-1:0]   m_axis_cq_tuser,

  // AXI-ST CC (Completer Completion): user -> controller
  input  logic [AXI_DATA_WIDTH-1:0]  s_axis_cc_tdata,
  input  logic [AXI_KEEP_WIDTH-1:0]  s_axis_cc_tkeep,
  input  logic                       s_axis_cc_tlast,
  input  logic                       s_axis_cc_tvalid,
  output logic [3:0]                 s_axis_cc_tready,
  input  logic [AXI_CC_USER_W-1:0]   s_axis_cc_tuser,

  // AXI-ST RQ (Requester Request): user -> controller
  input  logic [AXI_DATA_WIDTH-1:0]  s_axis_rq_tdata,
  input  logic [AXI_KEEP_WIDTH-1:0]  s_axis_rq_tkeep,
  input  logic                       s_axis_rq_tlast,
  input  logic                       s_axis_rq_tvalid,
  output logic [3:0]                 s_axis_rq_tready,
  input  logic [AXI_RQ_USER_W-1:0]   s_axis_rq_tuser,

  // AXI-ST RC (Requester Completion): controller -> user
  output logic [AXI_DATA_WIDTH-1:0]  m_axis_rc_tdata,
  output logic [AXI_KEEP_WIDTH-1:0]  m_axis_rc_tkeep,
  output logic                       m_axis_rc_tlast,
  output logic                       m_axis_rc_tvalid,
  input  logic                       m_axis_rc_tready,
  output logic [AXI_RC_USER_W-1:0]   m_axis_rc_tuser,

  // PG213 companion flow-control / tracking ports (single request per cycle)
  input  logic [1:0]                 pcie_cq_np_req,
  output logic [5:0]                 pcie_cq_np_req_count,
  output logic [5:0]                 pcie_rq_seq_num0,
  output logic                       pcie_rq_seq_num_vld0,
  output logic [9:0]                 pcie_rq_tag0,
  output logic                       pcie_rq_tag_vld0,
  output logic [9:0]                 pcie_rq_tag1,
  output logic                       pcie_rq_tag_vld1,
  output logic [3:0]                 pcie_rq_tag_av,
  output logic [3:0]                 pcie_tfc_nph_av,
  output logic [3:0]                 pcie_tfc_npd_av,

  // PG213 Configuration Flow Control (Table 32)
  output logic [7:0]                 cfg_fc_ph,
  output logic [11:0]                cfg_fc_pd,
  output logic [7:0]                 cfg_fc_nph,
  output logic [11:0]                cfg_fc_npd,
  output logic [7:0]                 cfg_fc_cplh,
  output logic [11:0]                cfg_fc_cpld,
  input  logic [2:0]                 cfg_fc_sel,

  // Configuration Management (PG213 Table 26)
  input  logic [9:0]                 cfg_mgmt_addr,
  input  logic [7:0]                 cfg_mgmt_function_number,
  input  logic                       cfg_mgmt_write,
  input  logic [31:0]                cfg_mgmt_write_data,
  input  logic [3:0]                 cfg_mgmt_byte_enable,
  input  logic                       cfg_mgmt_read,
  output logic [31:0]                cfg_mgmt_read_data,
  output logic                       cfg_mgmt_read_write_done,
  input  logic                       cfg_mgmt_debug_access,

  // Interrupts (PG213 MSI / MSI-X subset)
  input  logic [31:0]                cfg_interrupt_msi_int,
  output logic                       cfg_interrupt_msi_enable,
  output logic                       cfg_interrupt_msi_sent,
  output logic                       cfg_interrupt_msi_fail,
  input  logic [63:0]                cfg_interrupt_msix_address,
  input  logic [31:0]                cfg_interrupt_msix_data,
  input  logic                       cfg_interrupt_msix_int,
  output logic                       cfg_interrupt_msix_enable,
  output logic                       cfg_interrupt_msix_sent,
  output logic                       cfg_interrupt_msix_fail,

  // AER / advisory (PG213 subset)
  input  logic                       cfg_err_cor_in,
  input  logic                       cfg_err_uncor_in,
  output logic                       cfg_err_cor_out,
  output logic                       cfg_err_nonfatal_out,
  output logic                       cfg_err_fatal_out,

  // PIPE (controller / MAC view) — PG239-aligned; see rivet_pipe_if
  output logic [PIPE_DATA_WIDTH*LANES-1:0] pipe_txdata,
  output logic [2*LANES-1:0]               pipe_txdatak,
  output logic [LANES-1:0]                 pipe_txdata_valid,
  output logic [LANES-1:0]                 pipe_txstart_block,
  output logic [2*LANES-1:0]               pipe_txsync_header,
  input  logic [PIPE_DATA_WIDTH*LANES-1:0] pipe_rxdata,
  input  logic [2*LANES-1:0]               pipe_rxdatak,
  input  logic [LANES-1:0]                 pipe_rxdata_valid,
  input  logic [2*LANES-1:0]               pipe_rxstart_block,
  input  logic [2*LANES-1:0]               pipe_rxsync_header,
  output logic                             pipe_txdetectrx,
  output logic [LANES-1:0]                 pipe_txelecidle,
  output logic [LANES-1:0]                 pipe_txcompliance,
  output logic [LANES-1:0]                 pipe_rxpolarity,
  output logic [1:0]                       pipe_powerdown,
  output logic [2:0]                       pipe_rate,
  input  logic [LANES-1:0]                 pipe_rxvalid,
  input  logic [LANES-1:0]                 pipe_phystatus,
  input  logic [LANES-1:0]                 pipe_phystatus_rst,
  input  logic [LANES-1:0]                 pipe_rxelecidle,
  input  logic [3*LANES-1:0]               pipe_rxstatus,
  output logic [2:0]                       pipe_txmargin,
  output logic                             pipe_txswing,
  output logic                             pipe_txdeemph,
  output logic [2*LANES-1:0]               pipe_txeq_ctrl,
  output logic [4*LANES-1:0]               pipe_txeq_preset,
  output logic [6*LANES-1:0]               pipe_txeq_coeff,
  input  logic [5:0]                       pipe_txeq_fs,
  input  logic [5:0]                       pipe_txeq_lf,
  input  logic [18*LANES-1:0]              pipe_txeq_new_coeff,
  input  logic [LANES-1:0]                 pipe_txeq_done,
  output logic [2*LANES-1:0]               pipe_rxeq_ctrl,
  output logic [4*LANES-1:0]               pipe_rxeq_txpreset,
  input  logic [LANES-1:0]                 pipe_rxeq_preset_sel,
  input  logic [18*LANES-1:0]              pipe_rxeq_new_txcoeff,
  input  logic [LANES-1:0]                 pipe_rxeq_adapt_done,
  input  logic [LANES-1:0]                 pipe_rxeq_done,
  output logic                             pipe_as_mac_in_detect,
  output logic                             pipe_as_cdr_hold_req,
  output logic                             pipe_as_mac_in_L0,
  output logic [1:0]                       pipe_cfg_rx_pm_state,

  // Link status (PG213-style)
  output logic [5:0] cfg_ltssm_state,
  output logic       link_up,

  // Data link event pulses (pclk) for an external debug block; see
  // rivet_dll dbg_event_o. Leave unconnected when unused.
  output logic [4:0] dbg_dl_event_o
);

  import rivet_pkg::*;

`ifndef SYNTHESIS
  initial begin
    if (!(MODE == RIVET_MODE_EP || MODE == RIVET_MODE_RC ||
          MODE == RIVET_MODE_USP || MODE == RIVET_MODE_DSP))
      $error("rivet_pcie_ctrl: MODE must be EP/RC/USP/DSP (got %0d)", MODE);
    if (!(GEN == RIVET_GEN1 || GEN == RIVET_GEN2 || GEN == RIVET_GEN3 ||
          GEN == RIVET_GEN4))
      $error("rivet_pcie_ctrl supports GEN=1, 2, 3, or 4 only (got %0d)", GEN);
    if (!rivet_pipe_width_ok(GEN, PIPE_DATA_WIDTH))
      $error("rivet_pcie_ctrl: GEN=%0d does not allow PIPE_DATA_WIDTH=%0d",
             GEN, PIPE_DATA_WIDTH);
    if (!(LANES == 1 || LANES == 2 || LANES == 4))
      $error("rivet_pcie_ctrl LANES must be 1, 2, or 4");
  end
`endif

  // -------------------------------------------------------------------------
  // CDC resets (async assert both domains; sync deassert per clk)
  // -------------------------------------------------------------------------
  logic rst_n_por;
  logic user_rst_sync_n, pclk_rst_sync_n;
  logic user_rst_init_n, pclk_rst_init_n;

  assign rst_n_por = user_resetn & preset_n;

  cc_rstgen u_rst_user (
    .clk_i       (user_clk),
    .rst_ni      (rst_n_por),
    .test_mode_i (1'b0),
    .rst_no      (user_rst_sync_n),
    .init_no     (user_rst_init_n)
  );
  cc_rstgen u_rst_pclk (
    .clk_i       (pclk),
    .rst_ni      (rst_n_por),
    .test_mode_i (1'b0),
    .rst_no      (pclk_rst_sync_n),
    .init_no     (pclk_rst_init_n)
  );

  // -------------------------------------------------------------------------
  // DLL + TL (pclk); user AXI-ST / cfg_mgmt via CDC
  // -------------------------------------------------------------------------
  rivet_dll_mac_tx_beat_t dll_tx_beat;
  logic                   dll_tx_valid;
  logic                   dll_tx_ready;
  rivet_dll_mac_rx_beat_t dll_rx_beat;
  logic                   dll_rx_valid;
  logic                   dll_rx_ready;
  rivet_mac_dll_sb_t      mac_to_dll_sb;
  rivet_dll_mac_sb_t      dll_to_mac_sb;
  rivet_ltssm_state_e     ltssm_state;
  rivet_tl_dll_fc_sb_t    tl_to_dll_fc;
  rivet_dll_tl_fc_sb_t    dll_to_tl_fc;

  logic        cr_rx_acc, cr_tx_acc;
  logic [7:0]  cr_rx_h0, cr_tx_h0;
  logic [9:0]  cr_rx_len, cr_tx_len;
  logic        cr_rx_acc_cfg, cr_rx_acc_cq, cr_rx_acc_rc;
  logic [7:0]  cr_rx_h0_cfg, cr_rx_h0_cq, cr_rx_h0_rc;
  logic [9:0]  cr_rx_len_cfg, cr_rx_len_cq, cr_rx_len_rc;
  logic        cr_tx_acc_cfg, cr_tx_acc_cc, cr_tx_acc_rq, cr_tx_acc_msi;
  logic [7:0]  cr_tx_h0_cfg, cr_tx_h0_cc, cr_tx_h0_rq, cr_tx_h0_msi;
  logic [9:0]  cr_tx_len_cfg, cr_tx_len_cc, cr_tx_len_rq, cr_tx_len_msi;
  logic        cr_free_ph, cr_free_pd, cr_free_nph, cr_free_npd, cr_free_cplh, cr_free_cpld;
  logic [7:0]  cr_free_ph_a, cr_free_nph_a, cr_free_cplh_a;
  logic [11:0] cr_free_pd_a, cr_free_npd_a, cr_free_cpld_a;
  logic        cr_cons_ph, cr_cons_pd, cr_cons_nph, cr_cons_npd, cr_cons_cplh, cr_cons_cpld;
  logic [7:0]  cr_cons_ph_a, cr_cons_nph_a, cr_cons_cplh_a;
  logic [11:0] cr_cons_pd_a, cr_cons_npd_a, cr_cons_cpld_a;

  // User port and DLL beat: Gen2 is 64, Gen3 is 128, Gen4 is 256.
  localparam int unsigned TL_W = (AXI_DATA_WIDTH >= 256) ? 256 :
                                 (AXI_DATA_WIDTH >= 128) ? 128 : 64;
  localparam int unsigned TL_K = TL_W / 8;

  logic [TL_W-1:0] tl_rx_tdata;
  logic [TL_K-1:0] tl_rx_tkeep;
  logic [TL_W-1:0] tl_tx_tdata;
  logic [TL_K-1:0] tl_tx_tkeep;
  logic        tl_rx_tlast, tl_tx_tlast;
  logic        tl_rx_tvalid, tl_tx_tvalid;
  logic        tl_rx_tready, tl_tx_tready;
  logic        tl_rx_abort;
  logic        tl_rx_malf, cq_rx_malf;  // a Malformed request (length), to CQ
  // TX mux output, before the credit gate.
  logic [TL_W-1:0] tlm_tx_tdata;
  logic [TL_K-1:0] tlm_tx_tkeep;
  logic            tlm_tx_tlast, tlm_tx_tvalid, tlm_tx_tready;
  logic [TL_W-1:0] tls_tx_tdata;   // after the register slice
  logic [TL_K-1:0] tls_tx_tkeep;
  logic            tls_tx_tlast, tls_tx_tvalid, tls_tx_tready;
  // The credit class and data credits of a TLP's first beat, decoded before
  // the slice and carried through it beside the data, so the gate compares
  // them against the limits without decoding the header in the same cycle.
  rivet_fc_cls_e   tlm_tx_cls, tls_tx_cls;
  logic [11:0]     tlm_tx_need, tls_tx_need;
  assign tlm_tx_cls  = rivet_tlp_fc_class(tlm_tx_tdata[7:0]);
  assign tlm_tx_need = rivet_tlp_has_data(tlm_tx_tdata[7:0]) ?
                       rivet_tlp_data_credits(rivet_tlp_len_dw(tlm_tx_tdata[23:16], tlm_tx_tdata[31:24])) :
                       12'd0;

  logic [63:0] cfg_rx_d, cq_rx_d, cfg_tx_d, cc_tx_d, msi_tx_d;
  logic [7:0]  cfg_rx_k, cq_rx_k, cfg_tx_k, cc_tx_k, msi_tx_k;
  logic [TL_W-1:0] rc_rx_d;
  logic [TL_K-1:0] rc_rx_k;
  logic [TL_W-1:0] rq_tx_d;
  logic [TL_K-1:0] rq_tx_k;
  logic        cfg_rx_l, cq_rx_l, rc_rx_l, cfg_tx_l, cc_tx_l, rq_tx_l, msi_tx_l;
  logic        cfg_rx_v, cq_rx_v, rc_rx_v, cfg_tx_v, cc_tx_v, rq_tx_v, msi_tx_v;
  logic        cfg_rx_r, cq_rx_r, rc_rx_r, cfg_tx_r, cc_tx_r, rq_tx_r, msi_tx_r;

  logic        msi_enable_p, msix_enable_p;
  logic [31:0] msi_addr_p;
  logic [15:0] msi_data_p;
  logic [31:0] msi_int_p;
  logic [63:0] msix_addr_p;
  logic [31:0] msix_data_p;
  logic        msix_int_p;
  logic        msi_sent_p, msi_fail_p, msix_sent_p, msix_fail_p;
  logic        err_cor_p, err_uncor_p;
  logic        aer_set_cor, aer_set_nf;
  logic        ur_event, ur_posted;   // Unsupported Request seen (Device Status)
  logic        poison_cfg, poison_cq; // poisoned request seen (Status, Device Status)
  logic        malformed_cq;          // a Malformed request dropped (Device Status Fatal)
  // Correctable errors (6.2.7) for Device Status: the DLL's, and a Receiver
  // Error while the link is in L0.
  logic        dll_cor_err, mac_rx_err, cor_detected;
  // The DLL's Correctable Error events (bad TLP or DLLP, replay timeout or
  // rollover) reach the status registers and the error Messages one cycle
  // late: their logic sits at the end of the DLL's transmit and receive
  // paths, and the config RAM write behind it does not fit the same cycle.
  logic        dll_cor_err_raw;
  always_ff @(posedge pclk or negedge pclk_rst_sync_n) begin
    if (!pclk_rst_sync_n) dll_cor_err <= 1'b0;
    else                  dll_cor_err <= dll_cor_err_raw;
  end
  assign cor_detected = dll_cor_err || (mac_rx_err && (ltssm_state == RIVET_LTSSM_L0));
  logic        pme_to_req, pme_to_ack; // PME_Turn_Off seen, PME_TO_Ack built
  logic        ur_lock;
  logic        slot_pwr_valid;
  logic [7:0]  slot_pwr_value;
  logic [1:0]  slot_pwr_scale;
  logic [5:0]  rq_seq_p;
  logic        rq_seq_vld_p, rq_tag_vld_p;
  logic [9:0]  rq_tag_p;
  logic [3:0]  rq_tag_av_p;
  logic        rq_tag_free_p;
  // Outstanding non-posted requests by tag, for Unexpected Completions
  // (2.3.2): set when a request leaves for the DLL, cleared by its last
  // completion, all cleared while the link is down.
  logic [255:0] tag_pend_q;
  logic         tl_tx_sop_q;
  logic         rc_unexp_c, rc_cpl_done, rc_poison_c;
  // Registered: they only set error status, and the tag lookup is long.
  logic         rc_unexp, rc_poison;
  always_ff @(posedge pclk or negedge pclk_rst_sync_n) begin
    if (!pclk_rst_sync_n) {rc_unexp, rc_poison} <= 2'b00;
    else                  {rc_unexp, rc_poison} <= {rc_unexp_c, rc_poison_c};
  end
  logic [7:0]   rc_cpl_tag;
  function automatic logic tlp_np_req(input logic [7:0] b0);
    unique case (b0)
      RIVET_TLP_B0_MEMRD32, RIVET_TLP_B0_MEMRD64,
      RIVET_TLP_B0_MRDLK32, RIVET_TLP_B0_MRDLK64,
      RIVET_TLP_B0_IORD, RIVET_TLP_B0_IOWR,
      8'h04, 8'h05, 8'h44, 8'h45,                // CfgRd0/1, CfgWr0/1
      8'h4C, 8'h4D, 8'h4E, 8'h6C, 8'h6D, 8'h6E: // AtomicOps
        return 1'b1;
      default: return 1'b0;
    endcase
  endfunction
  always_ff @(posedge pclk or negedge pclk_rst_sync_n) begin
    if (!pclk_rst_sync_n) begin
      tag_pend_q  <= '0;
      tl_tx_sop_q <= 1'b1;
    end else begin
      if (tl_tx_tvalid && tl_tx_tready)
        tl_tx_sop_q <= tl_tx_tlast;
      if (!link_up)
        tag_pend_q <= '0;
      else begin
        if (rc_cpl_done)
          tag_pend_q[rc_cpl_tag] <= 1'b0;
        if (tl_tx_tvalid && tl_tx_tready && tl_tx_sop_q && tlp_np_req(tl_tx_tdata[7:0]))
          tag_pend_q[tl_tx_tdata[55:48]] <= 1'b1;
      end
    end
  end

  logic        fab_req, fab_write, fab_ack, fab_busy;
  logic [9:0]  fab_addr;
  logic [3:0]  fab_be;
  logic [31:0] fab_wdata, fab_rdata;
  logic [31:0] bar0_base, bar0_mask;
  logic        bar0_mem_en, bus_master_en;
  logic [7:0]  primary_bus;
  // {bus, devfn} captured by rivet_tl_cfg; Requester and Completer ID of
  // every TLP the function sends.
  logic [15:0] own_id;
  // Conventional reset of the function for upstream-facing modes: Hot Reset,
  // or the link going down (PCIe Base 2.9.1, DL_Down on an upstream port).
  // LinkUp falls in Hot Reset, Disabled and on link loss, not in Recovery,
  // and the DL state follows it. Configuration space and the captured ID
  // return to their reset values.
  logic        link_up_q;
  logic        cfg_soft_rst;
  always_ff @(posedge pclk or negedge pclk_rst_sync_n) begin
    if (!pclk_rst_sync_n) link_up_q <= 1'b0;
    else                  link_up_q <= link_up;
  end
  assign cfg_soft_rst = (MODE != RIVET_MODE_RC) && (MODE != RIVET_MODE_DSP) &&
                        ((ltssm_state == RIVET_LTSSM_HOT_RESET) ||
                         (link_up_q && !link_up));

  // Credit OR of Cfg + CQ/CC + RC/RQ paths
  assign cr_rx_acc = cr_rx_acc_cfg | cr_rx_acc_cq | cr_rx_acc_rc;
  assign cr_rx_h0  = cr_rx_acc_cfg ? cr_rx_h0_cfg :
                     (cr_rx_acc_cq ? cr_rx_h0_cq : cr_rx_h0_rc);
  assign cr_rx_len = cr_rx_acc_cfg ? cr_rx_len_cfg :
                     (cr_rx_acc_cq ? cr_rx_len_cq : cr_rx_len_rc);
  assign cr_tx_acc = cr_tx_acc_cfg | cr_tx_acc_cc | cr_tx_acc_rq | cr_tx_acc_msi;
  assign cr_tx_h0  = cr_tx_acc_cfg ? cr_tx_h0_cfg :
                     (cr_tx_acc_msi ? cr_tx_h0_msi :
                     (cr_tx_acc_cc ? cr_tx_h0_cc : cr_tx_h0_rq));
  assign cr_tx_len = cr_tx_acc_cfg ? cr_tx_len_cfg :
                     (cr_tx_acc_msi ? cr_tx_len_msi :
                     (cr_tx_acc_cc ? cr_tx_len_cc : cr_tx_len_rq));

  logic [9:0]  mgmt_p_addr;
  logic [7:0]  mgmt_p_fn;
  logic        mgmt_p_write, mgmt_p_read, mgmt_p_done;
  logic [31:0] mgmt_p_wdata, mgmt_p_rdata;
  logic [3:0]  mgmt_p_be;
  logic        mgmt_p_debug;

  rivet_cdc_cfg_mgmt u_cdc_cfg_mgmt (
    .user_clk_i                   (user_clk),
    .user_rst_ni                  (user_rst_sync_n),
    .pclk_i                       (pclk),
    .preset_ni                    (pclk_rst_sync_n),
    .cfg_mgmt_addr_i              (cfg_mgmt_addr),
    .cfg_mgmt_function_number_i   (cfg_mgmt_function_number),
    .cfg_mgmt_write_i             (cfg_mgmt_write),
    .cfg_mgmt_write_data_i        (cfg_mgmt_write_data),
    .cfg_mgmt_byte_enable_i       (cfg_mgmt_byte_enable),
    .cfg_mgmt_read_i              (cfg_mgmt_read),
    .cfg_mgmt_read_data_o         (cfg_mgmt_read_data),
    .cfg_mgmt_read_write_done_o   (cfg_mgmt_read_write_done),
    .cfg_mgmt_debug_access_i      (cfg_mgmt_debug_access),
    .space_addr_o                 (mgmt_p_addr),
    .space_function_number_o      (mgmt_p_fn),
    .space_write_o                (mgmt_p_write),
    .space_write_data_o           (mgmt_p_wdata),
    .space_byte_enable_o          (mgmt_p_be),
    .space_read_o                 (mgmt_p_read),
    .space_read_data_i            (mgmt_p_rdata),
    .space_read_write_done_i      (mgmt_p_done),
    .space_debug_access_o         (mgmt_p_debug)
  );

  logic [2:0] max_payload;  // Device Control Max_Payload_Size, for the replay timer
  logic       ext_synch;    // Link Control Extended Synch, for the LTSSM
  logic       pm_d3hot;     // PMCSR PowerState D3hot
  logic       pm_enter_l1, pm_enter_l23;  // DLL PM handshake done, to the LTSSM
  logic [4:0] err_en;       // {SERR#, UR, Fatal, Non-Fatal, Correctable Reporting Enable}
  logic [2:0] err_msg_pend_q, err_msg_ack;  // {ERR_FATAL, ERR_NONFATAL, ERR_COR}
  rivet_tl_cfg_space #(.MODE(MODE)) u_cfg_space (
    .clk_i                        (pclk),
    .rst_ni                       (pclk_rst_sync_n),
    .soft_rst_i                   (cfg_soft_rst),
    .fab_req_i                    (fab_req),
    .fab_write_i                  (fab_write),
    .fab_addr_i                   (fab_addr),
    .fab_be_i                     (fab_be),
    .fab_wdata_i                  (fab_wdata),
    .fab_rdata_o                  (fab_rdata),
    .fab_ack_o                    (fab_ack),
    .fab_busy_o                   (fab_busy),
    .cfg_mgmt_addr_i              (mgmt_p_addr),
    .cfg_mgmt_function_number_i   (mgmt_p_fn),
    .cfg_mgmt_write_i             (mgmt_p_write),
    .cfg_mgmt_write_data_i        (mgmt_p_wdata),
    .cfg_mgmt_byte_enable_i       (mgmt_p_be),
    .cfg_mgmt_read_i              (mgmt_p_read),
    .cfg_mgmt_read_data_o         (mgmt_p_rdata),
    .cfg_mgmt_read_write_done_o   (mgmt_p_done),
    .cfg_mgmt_debug_access_i      (mgmt_p_debug),
    .bar0_base_o                  (bar0_base),
    .bar0_mask_o                  (bar0_mask),
    .bar0_mem_en_o                (bar0_mem_en),
    .bus_master_en_o              (bus_master_en),
    .max_payload_o                (max_payload),
    .ext_synch_o                  (ext_synch),
    .d3hot_o                      (pm_d3hot),
    .err_en_o                     (err_en),
    .primary_bus_o                (primary_bus),
    .msi_enable_o                 (msi_enable_p),
    .msi_addr_o                   (msi_addr_p),
    .msi_data_o                   (msi_data_p),
    .aer_set_cor_i                (aer_set_cor),
    // Severity (6.2.3.2.4, Role-Based Error Reporting): a UR to a posted
    // request and a poisoned posted write are Non-Fatal. A UR to a
    // non-posted request (a poisoned one included) and a poisoned or
    // Unexpected Completion are Advisory Non-Fatal: Correctable.
    .aer_set_nonfatal_i           (aer_set_nf || poison_cq || ur_posted),
    .ur_detected_i                (ur_event | ur_posted),
    .poison_detected_i            (poison_cfg | poison_cq | rc_poison),
    .fatal_detected_i             (malformed_cq),
    .cor_detected_i               (cor_detected || rc_unexp || rc_poison || ur_event || poison_cfg),
    .slot_pwr_valid_i             (slot_pwr_valid),
    .slot_pwr_value_i             (slot_pwr_value),
    .slot_pwr_scale_i             (slot_pwr_scale),
    .link_up_i                    (link_up),
    // PCIe Cap Link Status: CLS 0001=2.5 / 0010=5.0; NLW = raw lane count.
    .link_speed_i                 (4'({1'b0, mac_to_dll_sb.pipe_rate} + 4'h1)),
    .link_width_i                 ({3'b0, mac_to_dll_sb.negotiated_width})
  );

  rivet_tl_rx_route #(.DATA_W(TL_W)) u_rx_route (
    .clk_i       (pclk),
    .rst_ni      (pclk_rst_sync_n),
    .s_tdata_i   (tl_rx_tdata),
    .s_tkeep_i   (tl_rx_tkeep),
    .s_tlast_i   (tl_rx_tlast),
    .s_tvalid_i  (tl_rx_tvalid),
    .s_abort_i   (tl_rx_abort),
    .s_malf_i    (tl_rx_malf),
    .s_tready_o  (tl_rx_tready),
    .cfg_tdata_o (cfg_rx_d),
    .cfg_tkeep_o (cfg_rx_k),
    .cfg_tlast_o (cfg_rx_l),
    .cfg_tvalid_o(cfg_rx_v),
    .cfg_tready_i(cfg_rx_r),
    .cq_tdata_o  (cq_rx_d),
    .cq_tkeep_o  (cq_rx_k),
    .cq_tlast_o  (cq_rx_l),
    .cq_tvalid_o (cq_rx_v),
    .cq_tready_i (cq_rx_r),
    .cq_malf_o   (cq_rx_malf),
    .rc_tdata_o  (rc_rx_d),
    .rc_tkeep_o  (rc_rx_k),
    .rc_tlast_o  (rc_rx_l),
    .rc_tvalid_o (rc_rx_v),
    .rc_tready_i (rc_rx_r)
  );

  // Unsupported Requests the CQ path does not forward go to the cfg block's
  // completer. The 256-bit CQ has none yet.
  logic        ur_req, ur_ack;
  logic [15:0] ur_req_id;
  logic [7:0]  ur_tag;
  logic [11:0] ur_byte_cnt;
  logic [6:0]  ur_lower_addr;

  rivet_tl_cfg #(.MODE(MODE)) u_tl_cfg (
    .clk_i        (pclk),
    .rst_ni       (pclk_rst_sync_n),
    .primary_bus_i(primary_bus),
    .own_id_o     (own_id),
    .soft_rst_i   (cfg_soft_rst),
    .rx_tdata_i   (cfg_rx_d),
    .rx_tkeep_i   (cfg_rx_k),
    .rx_tlast_i   (cfg_rx_l),
    .rx_tvalid_i  (cfg_rx_v),
    .rx_tready_o  (cfg_rx_r),
    .tx_tdata_o   (cfg_tx_d),
    .tx_tkeep_o   (cfg_tx_k),
    .tx_tlast_o   (cfg_tx_l),
    .tx_tvalid_o  (cfg_tx_v),
    .tx_tready_i  (cfg_tx_r),
    .fab_req_o    (fab_req),
    .fab_write_o  (fab_write),
    .fab_addr_o   (fab_addr),
    .fab_be_o     (fab_be),
    .fab_wdata_o  (fab_wdata),
    .fab_rdata_i  (fab_rdata),
    .fab_ack_i    (fab_ack),
    .fab_busy_i   (fab_busy),
    .ur_req_i        (ur_req),
    .ur_req_id_i     (ur_req_id),
    .ur_tag_i        (ur_tag),
    .ur_byte_cnt_i   (ur_byte_cnt),
    .ur_lower_addr_i (ur_lower_addr),
    .ur_lock_i       (ur_lock),
    .pme_to_req_i    (pme_to_req),
    .pme_to_ack_o    (pme_to_ack),
    .err_msg_pend_i  (err_msg_pend_q),
    .err_msg_ack_o   (err_msg_ack),
    .ur_ack_o        (ur_ack),
    .ur_event_o      (ur_event),
    .poison_event_o  (poison_cfg),
    .rx_accept_o  (cr_rx_acc_cfg),
    .rx_hdr0_o    (cr_rx_h0_cfg),
    .rx_len_dw_o  (cr_rx_len_cfg),
    .tx_accept_o  (cr_tx_acc_cfg),
    .tx_hdr0_o    (cr_tx_h0_cfg),
    .tx_len_dw_o  (cr_tx_len_cfg)
  );

  logic [AXI_DATA_WIDTH-1:0] cq_p_tdata, cq_u_tdata;
  logic [AXI_KEEP_WIDTH-1:0] cq_p_tkeep, cq_u_tkeep;
  logic                      cq_p_tlast, cq_p_tvalid, cq_p_tready;
  logic                      cq_u_tlast, cq_u_tvalid;
  logic [AXI_CQ_USER_W-1:0]  cq_p_tuser, cq_u_tuser;
  logic [1:0]                cq_np_req_p;
  logic [5:0]                cq_np_cnt_p;

  rivet_cdc_sync_bus #(.WIDTH(2)) u_sync_np_req (
    .dst_clk_i  (pclk),
    .dst_rst_ni (pclk_rst_sync_n),
    .src_i      (pcie_cq_np_req),
    .dst_o      (cq_np_req_p)
  );
  rivet_cdc_sync_bus #(.WIDTH(6)) u_sync_np_cnt (
    .dst_clk_i  (user_clk),
    .dst_rst_ni (user_rst_sync_n),
    .src_i      (cq_np_cnt_p),
    .dst_o      (pcie_cq_np_req_count)
  );

  generate
    if (AXI_DATA_WIDTH >= 256) begin : g_cq256
      rivet_tl_cq256 u_tl_cq (
        .clk_i              (pclk),
        .rst_ni             (pclk_rst_sync_n),
        .rx_tdata_i         (cq_rx_d),
        .rx_tkeep_i         (cq_rx_k),
        .rx_tlast_i         (cq_rx_l),
        .rx_tvalid_i        (cq_rx_v),
        .rx_tready_o        (cq_rx_r),
        .bar0_base_i        (bar0_base),
        .bar0_mask_i        (bar0_mask),
        .bar0_mem_en_i      (bar0_mem_en),
        .cq_np_req_i        (cq_np_req_p),
        .cq_np_req_count_o  (cq_np_cnt_p),
        .m_axis_cq_tdata    (cq_p_tdata),
        .m_axis_cq_tkeep    (cq_p_tkeep),
        .m_axis_cq_tlast    (cq_p_tlast),
        .m_axis_cq_tvalid   (cq_p_tvalid),
        .m_axis_cq_tready   (cq_p_tready),
        .m_axis_cq_tuser    (cq_p_tuser),
        .rx_accept_o        (cr_rx_acc_cq),
        .rx_hdr0_o          (cr_rx_h0_cq),
        .rx_len_dw_o        (cr_rx_len_cq)
      );
      assign ur_req        = 1'b0;
      assign ur_req_id     = '0;
      assign ur_tag        = '0;
      assign ur_byte_cnt   = '0;
      assign ur_lower_addr = '0;
      assign ur_posted     = 1'b0;
      assign ur_lock        = 1'b0;
      assign slot_pwr_valid = 1'b0;
      assign slot_pwr_value = '0;
      assign slot_pwr_scale = '0;
      assign poison_cq      = 1'b0;
      assign malformed_cq   = 1'b0;
      assign pme_to_req     = 1'b0;
    end else begin : g_cq64
      rivet_tl_cq u_tl_cq (
        .clk_i              (pclk),
        .rst_ni             (pclk_rst_sync_n),
        .rx_tdata_i         (cq_rx_d),
        .rx_tkeep_i         (cq_rx_k),
        .rx_tlast_i         (cq_rx_l),
        .rx_tvalid_i        (cq_rx_v),
        .rx_tready_o        (cq_rx_r),
        .bar0_base_i        (bar0_base),
        .bar0_mask_i        (bar0_mask),
        .bar0_mem_en_i      (bar0_mem_en),
        .cq_np_req_i        (cq_np_req_p),
        .cq_np_req_count_o  (cq_np_cnt_p),
        .m_axis_cq_tdata    (cq_p_tdata),
        .m_axis_cq_tkeep    (cq_p_tkeep),
        .m_axis_cq_tlast    (cq_p_tlast),
        .m_axis_cq_tvalid   (cq_p_tvalid),
        .m_axis_cq_tready   (cq_p_tready),
        .m_axis_cq_tuser    (cq_p_tuser),
        .ur_req_o           (ur_req),
        .ur_req_id_o        (ur_req_id),
        .ur_tag_o           (ur_tag),
        .ur_byte_cnt_o      (ur_byte_cnt),
        .ur_lower_addr_o    (ur_lower_addr),
        .ur_ack_i           (ur_ack),
        .ur_posted_o        (ur_posted),
        .ur_lock_o          (ur_lock),
        .slot_pwr_valid_o   (slot_pwr_valid),
        .slot_pwr_value_o   (slot_pwr_value),
        .slot_pwr_scale_o   (slot_pwr_scale),
        .poison_o           (poison_cq),
        .mps_i              (max_payload),
        .malformed_o        (malformed_cq),
        .rx_malf_i          (cq_rx_malf),
        .pme_to_req_o       (pme_to_req),
        .pme_to_ack_i       (pme_to_ack),
        .rx_accept_o        (cr_rx_acc_cq),
        .rx_hdr0_o          (cr_rx_h0_cq),
        .rx_len_dw_o        (cr_rx_len_cq)
      );
    end
  endgenerate

  rivet_cdc_axis #(
    .DATA_W (AXI_DATA_WIDTH),
    .KEEP_W (AXI_KEEP_WIDTH),
    .USER_W (AXI_CQ_USER_W),
    .DEPTH  (256)
  ) u_cdc_cq (
    .s_clk_i    (pclk),
    .s_rst_ni   (pclk_rst_sync_n),
    .s_tdata_i  (cq_p_tdata),
    .s_tkeep_i  (cq_p_tkeep),
    .s_tlast_i  (cq_p_tlast),
    .s_tvalid_i (cq_p_tvalid),
    .s_tready_o (cq_p_tready),
    .s_tuser_i  (cq_p_tuser),
    .m_clk_i    (user_clk),
    .m_rst_ni   (user_rst_sync_n),
    .m_tdata_o  (cq_u_tdata),
    .m_tkeep_o  (cq_u_tkeep),
    .m_tlast_o  (cq_u_tlast),
    .m_tvalid_o (cq_u_tvalid),
    .m_tready_i (m_axis_cq_tready),
    .m_tuser_o  (cq_u_tuser)
  );

  assign m_axis_cq_tdata  = cq_u_tdata;
  assign m_axis_cq_tkeep  = cq_u_tkeep;
  assign m_axis_cq_tlast  = cq_u_tlast;
  assign m_axis_cq_tvalid = cq_u_tvalid;
  assign m_axis_cq_tuser  = cq_u_tuser;

  logic [AXI_DATA_WIDTH-1:0] cc_u_tdata, cc_p_tdata;
  logic [AXI_KEEP_WIDTH-1:0] cc_u_tkeep, cc_p_tkeep;
  logic                      cc_u_tlast, cc_u_tvalid, cc_u_tready;
  logic                      cc_p_tlast, cc_p_tvalid, cc_p_tready;
  logic [AXI_CC_USER_W-1:0]  cc_u_tuser, cc_p_tuser;

  assign cc_u_tdata  = s_axis_cc_tdata;
  assign cc_u_tkeep  = s_axis_cc_tkeep;
  assign cc_u_tlast  = s_axis_cc_tlast;
  assign cc_u_tvalid = s_axis_cc_tvalid;
  assign cc_u_tuser  = s_axis_cc_tuser;
  assign s_axis_cc_tready = {4{cc_u_tready}};

  rivet_cdc_axis #(
    .DATA_W (AXI_DATA_WIDTH),
    .KEEP_W (AXI_KEEP_WIDTH),
    .USER_W (AXI_CC_USER_W),
    .DEPTH  (256)
  ) u_cdc_cc (
    .s_clk_i    (user_clk),
    .s_rst_ni   (user_rst_sync_n),
    .s_tdata_i  (cc_u_tdata),
    .s_tkeep_i  (cc_u_tkeep),
    .s_tlast_i  (cc_u_tlast),
    .s_tvalid_i (cc_u_tvalid),
    .s_tready_o (cc_u_tready),
    .s_tuser_i  (cc_u_tuser),
    .m_clk_i    (pclk),
    .m_rst_ni   (pclk_rst_sync_n),
    .m_tdata_o  (cc_p_tdata),
    .m_tkeep_o  (cc_p_tkeep),
    .m_tlast_o  (cc_p_tlast),
    .m_tvalid_o (cc_p_tvalid),
    .m_tready_i (cc_p_tready),
    .m_tuser_o  (cc_p_tuser)
  );

  generate
    if (AXI_DATA_WIDTH >= 256) begin : g_cc256
      rivet_tl_cc256 u_tl_cc (
        .clk_i            (pclk),
        .rst_ni           (pclk_rst_sync_n),
        .own_id_i         (own_id),
        .s_axis_cc_tdata  (cc_p_tdata),
        .s_axis_cc_tkeep  (cc_p_tkeep),
        .s_axis_cc_tlast  (cc_p_tlast),
        .s_axis_cc_tvalid (cc_p_tvalid),
        .s_axis_cc_tready (cc_p_tready),
        .s_axis_cc_tuser  (cc_p_tuser),
        .tx_tdata_o       (cc_tx_d),
        .tx_tkeep_o       (cc_tx_k),
        .tx_tlast_o       (cc_tx_l),
        .tx_tvalid_o      (cc_tx_v),
        .tx_tready_i      (cc_tx_r),
        .tx_accept_o      (cr_tx_acc_cc),
        .tx_hdr0_o        (cr_tx_h0_cc),
        .tx_len_dw_o      (cr_tx_len_cc)
      );
    end else begin : g_cc64
      rivet_tl_cc u_tl_cc (
        .clk_i            (pclk),
        .rst_ni           (pclk_rst_sync_n),
        .own_id_i         (own_id),
        .s_axis_cc_tdata  (cc_p_tdata),
        .s_axis_cc_tkeep  (cc_p_tkeep[1:0]),
        .s_axis_cc_tlast  (cc_p_tlast),
        .s_axis_cc_tvalid (cc_p_tvalid),
        .s_axis_cc_tready (cc_p_tready),
        .s_axis_cc_tuser  (cc_p_tuser),
        .tx_tdata_o       (cc_tx_d),
        .tx_tkeep_o       (cc_tx_k),
        .tx_tlast_o       (cc_tx_l),
        .tx_tvalid_o      (cc_tx_v),
        .tx_tready_i      (cc_tx_r),
        .tx_accept_o      (cr_tx_acc_cc),
        .tx_hdr0_o        (cr_tx_h0_cc),
        .tx_len_dw_o      (cr_tx_len_cc)
      );
    end
  endgenerate

  // ---- RQ (user → pclk) + RC (pclk → user) ----
  logic [AXI_DATA_WIDTH-1:0] rq_u_tdata, rq_p_tdata;
  logic [AXI_KEEP_WIDTH-1:0] rq_u_tkeep, rq_p_tkeep;
  logic                      rq_u_tlast, rq_u_tvalid, rq_u_tready;
  logic                      rq_p_tlast, rq_p_tvalid, rq_p_tready;
  logic                      rq_f_tvalid, rq_f_tready;
  logic [AXI_RQ_USER_W-1:0]  rq_u_tuser, rq_p_tuser;
  // 0 = descriptor beat 0, 1 = descriptor beat 1, 2 = payload.
  logic [1:0]                rq_ph_q;
  logic                      rq_user_cfg_stall;
  logic                      rq_user_fire;

  function automatic logic rq_is_cfg(input logic [3:0] req);
    return (req == RIVET_RQ_REQ_CFGRD0) || (req == RIVET_RQ_REQ_CFGRD1) ||
           (req == RIVET_RQ_REQ_CFGWR0) || (req == RIVET_RQ_REQ_CFGWR1);
  endfunction

  // Config request types are only legal on the root port. On the 64-bit
  // port the type is descriptor beat 1. On the 128- and 256-bit ports both
  // halves ride in beat 0, with the type at [78:75].
  // Zero-extend so the wide descriptor index is legal when the port is 64.
  wire [127:0] rq_desc_w = 128'(s_axis_rq_tdata);
  wire [3:0] rq_req_now = (AXI_DATA_WIDTH >= 128) ? rq_desc_w[78:75]
                                                  : rq_desc_w[14:11];
  wire       rq_desc_beat = (AXI_DATA_WIDTH >= 128) ? (rq_ph_q == 2'd0)
                                                    : (rq_ph_q == 2'd1);
  assign rq_user_cfg_stall = (MODE != RIVET_MODE_RC) && rq_desc_beat &&
                             s_axis_rq_tvalid && rq_is_cfg(rq_req_now);
  assign rq_user_fire = s_axis_rq_tvalid && rq_u_tready && !rq_user_cfg_stall;

  assign rq_u_tdata  = s_axis_rq_tdata;
  assign rq_u_tkeep  = s_axis_rq_tkeep;
  assign rq_u_tlast  = s_axis_rq_tlast;
  assign rq_u_tvalid = s_axis_rq_tvalid && !rq_user_cfg_stall;
  assign rq_u_tuser  = s_axis_rq_tuser;
  assign s_axis_rq_tready = {4{rq_u_tready && !rq_user_cfg_stall}};

  always_ff @(posedge user_clk or negedge user_rst_sync_n) begin
    if (!user_rst_sync_n)
      rq_ph_q <= 2'd0;
    else if (rq_user_fire) begin
      if (s_axis_rq_tlast)
        rq_ph_q <= 2'd0;
      else if (AXI_DATA_WIDTH >= 128)
        rq_ph_q <= 2'd2;
      else if (rq_ph_q == 2'd0)
        rq_ph_q <= 2'd1;
      else
        rq_ph_q <= 2'd2;
    end
  end

  rivet_cdc_axis #(
    .DATA_W (AXI_DATA_WIDTH),
    .KEEP_W (AXI_KEEP_WIDTH),
    .USER_W (AXI_RQ_USER_W),
    .DEPTH  (256)
  ) u_cdc_rq (
    .s_clk_i    (user_clk),
    .s_rst_ni   (user_rst_sync_n),
    .s_tdata_i  (rq_u_tdata),
    .s_tkeep_i  (rq_u_tkeep),
    .s_tlast_i  (rq_u_tlast),
    .s_tvalid_i (rq_u_tvalid),
    .s_tready_o (rq_u_tready),
    .s_tuser_i  (rq_u_tuser),
    .m_clk_i    (pclk),
    .m_rst_ni   (pclk_rst_sync_n),
    .m_tdata_o  (rq_p_tdata),
    .m_tkeep_o  (rq_p_tkeep),
    .m_tlast_o  (rq_p_tlast),
    .m_tvalid_o (rq_f_tvalid),
    .m_tready_i (rq_f_tready),
    .m_tuser_o  (rq_p_tuser)
  );

  // After a conventional reset (cfg_soft_rst) the function may not use a
  // request the user gave before it, and may not start one until software
  // sets Bus Master Enable again. Whole packets from the RQ FIFO are dropped
  // in that window. A packet the RQ already started is passed to its end, so
  // the RQ never waits inside a packet.
  // cfg_soft_rst can be a single cycle (link down without Hot Reset), and Bus
  // Master Enable falls only once configuration space takes the reset, so the
  // window ends on BME seen with configuration space idle (fab_busy low).
  logic rq_in_pkt_q, rq_drop_pkt_q, rq_flush_q, rq_drop_now;
  assign rq_drop_now = rq_in_pkt_q ? rq_drop_pkt_q : rq_flush_q;
  assign rq_p_tvalid = rq_f_tvalid && !rq_drop_now;
  assign rq_f_tready = rq_drop_now || rq_p_tready;
  always_ff @(posedge pclk or negedge pclk_rst_sync_n) begin
    if (!pclk_rst_sync_n) begin
      rq_in_pkt_q   <= 1'b0;
      rq_drop_pkt_q <= 1'b0;
      rq_flush_q    <= 1'b0;
    end else begin
      if (cfg_soft_rst)
        rq_flush_q <= 1'b1;
      else if (bus_master_en && !fab_busy)
        rq_flush_q <= 1'b0;
      if (rq_f_tvalid && rq_f_tready) begin
        if (!rq_in_pkt_q)
          rq_drop_pkt_q <= rq_flush_q;
        rq_in_pkt_q <= !rq_p_tlast;
      end
    end
  end

  generate
    if (AXI_DATA_WIDTH >= 256) begin : g_rq256
      rivet_tl_rq_g4 #(.MODE(MODE)) u_tl_rq (
        .clk_i             (pclk),
        .rst_ni            (pclk_rst_sync_n),
        .bus_master_en_i   (bus_master_en),
        .own_id_i          (own_id),
        .primary_bus_i     (primary_bus),
        .s_axis_rq_tdata   (rq_p_tdata),
        .s_axis_rq_tkeep   (rq_p_tkeep),
        .s_axis_rq_tlast   (rq_p_tlast),
        .s_axis_rq_tvalid  (rq_p_tvalid),
        .s_axis_rq_tready  (rq_p_tready),
        .s_axis_rq_tuser   (rq_p_tuser),
        .tx_tdata_o        (rq_tx_d),
        .tx_tkeep_o        (rq_tx_k),
        .tx_tlast_o        (rq_tx_l),
        .tx_tvalid_o       (rq_tx_v),
        .tx_tready_i       (rq_tx_r),
        .tx_accept_o       (cr_tx_acc_rq),
        .tx_hdr0_o         (cr_tx_h0_rq),
        .tx_len_dw_o       (cr_tx_len_rq),
        .rq_seq_num_o      (rq_seq_p),
        .rq_seq_num_vld_o  (rq_seq_vld_p),
        .rq_tag_o          (rq_tag_p),
        .rq_tag_vld_o      (rq_tag_vld_p),
        .rq_tag_av_o       (rq_tag_av_p),
        .tag_free_i        (rq_tag_free_p)
      );
    end else if (AXI_DATA_WIDTH == 128) begin : g_rq128
      rivet_tl_rq_wide #(.MODE(MODE)) u_tl_rq (
        .clk_i             (pclk),
        .rst_ni            (pclk_rst_sync_n),
        .bus_master_en_i   (bus_master_en),
        .own_id_i          (own_id),
        .primary_bus_i     (primary_bus),
        .s_axis_rq_tdata   (rq_p_tdata),
        .s_axis_rq_tkeep   (rq_p_tkeep),
        .s_axis_rq_tlast   (rq_p_tlast),
        .s_axis_rq_tvalid  (rq_p_tvalid),
        .s_axis_rq_tready  (rq_p_tready),
        .s_axis_rq_tuser   (rq_p_tuser),
        .tx_tdata_o        (rq_tx_d),
        .tx_tkeep_o        (rq_tx_k),
        .tx_tlast_o        (rq_tx_l),
        .tx_tvalid_o       (rq_tx_v),
        .tx_tready_i       (rq_tx_r),
        .tx_accept_o       (cr_tx_acc_rq),
        .tx_hdr0_o         (cr_tx_h0_rq),
        .tx_len_dw_o       (cr_tx_len_rq),
        .rq_seq_num_o      (rq_seq_p),
        .rq_seq_num_vld_o  (rq_seq_vld_p),
        .rq_tag_o          (rq_tag_p),
        .rq_tag_vld_o      (rq_tag_vld_p),
        .rq_tag_av_o       (rq_tag_av_p),
        .tag_free_i        (rq_tag_free_p)
      );
    end else begin : g_rq64
      rivet_tl_rq #(.MODE(MODE)) u_tl_rq (
        .clk_i             (pclk),
        .rst_ni            (pclk_rst_sync_n),
        .bus_master_en_i   (bus_master_en),
        .own_id_i          (own_id),
        .primary_bus_i     (primary_bus),
        .s_axis_rq_tdata   (rq_p_tdata),
        .s_axis_rq_tkeep   (rq_p_tkeep[1:0]),
        .s_axis_rq_tlast   (rq_p_tlast),
        .s_axis_rq_tvalid  (rq_p_tvalid),
        .s_axis_rq_tready  (rq_p_tready),
        .s_axis_rq_tuser   (rq_p_tuser),
        .tx_tdata_o        (rq_tx_d),
        .tx_tkeep_o        (rq_tx_k),
        .tx_tlast_o        (rq_tx_l),
        .tx_tvalid_o       (rq_tx_v),
        .tx_tready_i       (rq_tx_r),
        .tx_accept_o       (cr_tx_acc_rq),
        .tx_hdr0_o         (cr_tx_h0_rq),
        .tx_len_dw_o       (cr_tx_len_rq),
        .rq_seq_num_o      (rq_seq_p),
        .rq_seq_num_vld_o  (rq_seq_vld_p),
        .rq_tag_o          (rq_tag_p),
        .rq_tag_vld_o      (rq_tag_vld_p),
        .rq_tag_av_o       (rq_tag_av_p),
        .tag_free_i        (rq_tag_free_p)
      );
    end
  endgenerate

  logic [AXI_DATA_WIDTH-1:0] rc_p_tdata, rc_u_tdata;
  logic [AXI_KEEP_WIDTH-1:0] rc_p_tkeep, rc_u_tkeep;
  logic                      rc_p_tlast, rc_p_tvalid, rc_p_tready;
  logic                      rc_u_tlast, rc_u_tvalid;
  logic [AXI_RC_USER_W-1:0]  rc_p_tuser, rc_u_tuser;

  generate
    if (AXI_DATA_WIDTH >= 256) begin : g_rc256
      rivet_tl_rc_wide #(.DATA_W(AXI_DATA_WIDTH)) u_tl_rc (
        .clk_i            (pclk),
        .rst_ni           (pclk_rst_sync_n),
        .rx_tdata_i       (rc_rx_d),
        .rx_tkeep_i       (rc_rx_k),
        .rx_tlast_i       (rc_rx_l),
        .rx_tvalid_i      (rc_rx_v),
        .rx_abort_i       (tl_rx_abort),
        .rx_tready_o      (rc_rx_r),
        .m_axis_rc_tdata  (rc_p_tdata),
        .m_axis_rc_tkeep  (rc_p_tkeep),
        .m_axis_rc_tlast  (rc_p_tlast),
        .m_axis_rc_tvalid (rc_p_tvalid),
        .m_axis_rc_tready (rc_p_tready),
        .m_axis_rc_tuser  (rc_p_tuser),
        .rx_accept_o      (cr_rx_acc_rc),
        .rx_hdr0_o        (cr_rx_h0_rc),
        .rx_len_dw_o      (cr_rx_len_rc),
        .tag_free_o       (rq_tag_free_p),
        .tag_pend_i       (tag_pend_q),
        .unexp_o          (rc_unexp_c),
        .cpl_done_o       (rc_cpl_done),
        .cpl_tag_o        (rc_cpl_tag),
        .poison_o         (rc_poison_c)
      );
    end else if (AXI_DATA_WIDTH == 128) begin : g_rc128
      rivet_tl_rc_wide #(.DATA_W(AXI_DATA_WIDTH)) u_tl_rc (
        .clk_i            (pclk),
        .rst_ni           (pclk_rst_sync_n),
        .rx_tdata_i       (128'(rc_rx_d)),
        .rx_tkeep_i       (16'(rc_rx_k)),
        .rx_tlast_i       (rc_rx_l),
        .rx_tvalid_i      (rc_rx_v),
        .rx_abort_i       (tl_rx_abort),
        .rx_tready_o      (rc_rx_r),
        .m_axis_rc_tdata  (rc_p_tdata),
        .m_axis_rc_tkeep  (rc_p_tkeep),
        .m_axis_rc_tlast  (rc_p_tlast),
        .m_axis_rc_tvalid (rc_p_tvalid),
        .m_axis_rc_tready (rc_p_tready),
        .m_axis_rc_tuser  (rc_p_tuser),
        .rx_accept_o      (cr_rx_acc_rc),
        .rx_hdr0_o        (cr_rx_h0_rc),
        .rx_len_dw_o      (cr_rx_len_rc),
        .tag_free_o       (rq_tag_free_p),
        .tag_pend_i       (tag_pend_q),
        .unexp_o          (rc_unexp_c),
        .cpl_done_o       (rc_cpl_done),
        .cpl_tag_o        (rc_cpl_tag),
        .poison_o         (rc_poison_c)
      );
    end else begin : g_rc64
      rivet_tl_rc #(.DATA_W(AXI_DATA_WIDTH)) u_tl_rc (
        .clk_i            (pclk),
        .rst_ni           (pclk_rst_sync_n),
        .rx_tdata_i       (rc_rx_d[63:0]),
        .rx_tkeep_i       (rc_rx_k[7:0]),
        .rx_tlast_i       (rc_rx_l),
        .rx_tvalid_i      (rc_rx_v),
        .rx_tready_o      (rc_rx_r),
        .m_axis_rc_tdata  (rc_p_tdata),
        .m_axis_rc_tkeep  (rc_p_tkeep),
        .m_axis_rc_tlast  (rc_p_tlast),
        .m_axis_rc_tvalid (rc_p_tvalid),
        .m_axis_rc_tready (rc_p_tready),
        .m_axis_rc_tuser  (rc_p_tuser),
        .rx_accept_o      (cr_rx_acc_rc),
        .rx_hdr0_o        (cr_rx_h0_rc),
        .rx_len_dw_o      (cr_rx_len_rc),
        .tag_free_o       (rq_tag_free_p),
        .rx_abort_i       (tl_rx_abort),
        .tag_pend_i       (tag_pend_q),
        .unexp_o          (rc_unexp_c),
        .cpl_done_o       (rc_cpl_done),
        .cpl_tag_o        (rc_cpl_tag),
        .poison_o         (rc_poison_c)
      );
    end
  endgenerate

  rivet_cdc_axis #(
    .DATA_W (AXI_DATA_WIDTH),
    .KEEP_W (AXI_KEEP_WIDTH),
    .USER_W (AXI_RC_USER_W),
    .DEPTH  (256)
  ) u_cdc_rc (
    .s_clk_i    (pclk),
    .s_rst_ni   (pclk_rst_sync_n),
    .s_tdata_i  (rc_p_tdata),
    .s_tkeep_i  (rc_p_tkeep),
    .s_tlast_i  (rc_p_tlast),
    .s_tvalid_i (rc_p_tvalid),
    .s_tready_o (rc_p_tready),
    .s_tuser_i  (rc_p_tuser),
    .m_clk_i    (user_clk),
    .m_rst_ni   (user_rst_sync_n),
    .m_tdata_o  (rc_u_tdata),
    .m_tkeep_o  (rc_u_tkeep),
    .m_tlast_o  (rc_u_tlast),
    .m_tvalid_o (rc_u_tvalid),
    .m_tready_i (m_axis_rc_tready),
    .m_tuser_o  (rc_u_tuser)
  );

  assign m_axis_rc_tdata  = rc_u_tdata;
  assign m_axis_rc_tkeep  = rc_u_tkeep;
  assign m_axis_rc_tlast  = rc_u_tlast;
  assign m_axis_rc_tvalid = rc_u_tvalid;
  assign m_axis_rc_tuser  = rc_u_tuser;

  // Sync interrupt / AER inputs user_clk → pclk
  rivet_cdc_sync_bus #(.WIDTH(32)) u_sync_msi_int (
    .dst_clk_i(pclk), .dst_rst_ni(pclk_rst_sync_n),
    .src_i(cfg_interrupt_msi_int), .dst_o(msi_int_p)
  );
  rivet_cdc_sync_bus #(.WIDTH(64)) u_sync_msix_addr (
    .dst_clk_i(pclk), .dst_rst_ni(pclk_rst_sync_n),
    .src_i(cfg_interrupt_msix_address), .dst_o(msix_addr_p)
  );
  rivet_cdc_sync_bus #(.WIDTH(32)) u_sync_msix_data (
    .dst_clk_i(pclk), .dst_rst_ni(pclk_rst_sync_n),
    .src_i(cfg_interrupt_msix_data), .dst_o(msix_data_p)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_msix_int (
    .dst_clk_i(pclk), .dst_rst_ni(pclk_rst_sync_n),
    .src_i(cfg_interrupt_msix_int), .dst_o(msix_int_p)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_err_cor (
    .dst_clk_i(pclk), .dst_rst_ni(pclk_rst_sync_n),
    .src_i(cfg_err_cor_in), .dst_o(err_cor_p)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_err_uncor (
    .dst_clk_i(pclk), .dst_rst_ni(pclk_rst_sync_n),
    .src_i(cfg_err_uncor_in), .dst_o(err_uncor_p)
  );

  assign msix_enable_p = 1'b1; // external-table path; no MSI-X cap table yet

  rivet_tl_msi u_tl_msi (
    .clk_i           (pclk),
    .rst_ni          (pclk_rst_sync_n),
    .bus_master_en_i (bus_master_en),
    .own_id_i        (own_id),
    .link_up_i       (link_up),
    .msi_enable_i    (msi_enable_p),
    .msi_addr_i      (msi_addr_p),
    .msi_data_i      (msi_data_p),
    .msi_int_i       (msi_int_p),
    .msi_enable_o    (),
    .msi_sent_o      (msi_sent_p),
    .msi_fail_o      (msi_fail_p),
    .msix_enable_i   (msix_enable_p),
    .msix_addr_i     (msix_addr_p),
    .msix_data_i     (msix_data_p),
    .msix_int_i      (msix_int_p),
    .msix_sent_o     (msix_sent_p),
    .msix_fail_o     (msix_fail_p),
    .tx_tdata_o      (msi_tx_d),
    .tx_tkeep_o      (msi_tx_k),
    .tx_tlast_o      (msi_tx_l),
    .tx_tvalid_o     (msi_tx_v),
    .tx_tready_i     (msi_tx_r),
    .tx_accept_o     (cr_tx_acc_msi),
    .tx_hdr0_o       (cr_tx_h0_msi),
    .tx_len_dw_o     (cr_tx_len_msi)
  );

  logic err_cor_out_p, err_nf_out_p, err_fatal_out_p;

  rivet_tl_aer u_tl_aer (
    .clk_i              (pclk),
    .rst_ni             (pclk_rst_sync_n),
    .err_cor_in_i       (err_cor_p),
    .err_uncor_in_i     (err_uncor_p),
    .err_cor_out_o      (err_cor_out_p),
    .err_nonfatal_out_o (err_nf_out_p),
    .err_fatal_out_o    (err_fatal_out_p),
    .set_cor_o          (aer_set_cor),
    .set_nonfatal_o     (aer_set_nf)
  );

  // MSI / AER status → user_clk
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_msi_en (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(msi_enable_p), .dst_o(cfg_interrupt_msi_enable)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_msi_sent (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(msi_sent_p), .dst_o(cfg_interrupt_msi_sent)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_msi_fail (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(msi_fail_p), .dst_o(cfg_interrupt_msi_fail)
  );
  assign cfg_interrupt_msix_enable = 1'b1;
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_msix_sent (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(msix_sent_p), .dst_o(cfg_interrupt_msix_sent)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_msix_fail (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(msix_fail_p), .dst_o(cfg_interrupt_msix_fail)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_err_cor_o (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(err_cor_out_p), .dst_o(cfg_err_cor_out)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_err_nf_o (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(err_nf_out_p), .dst_o(cfg_err_nonfatal_out)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_err_fatal_o (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(err_fatal_out_p), .dst_o(cfg_err_fatal_out)
  );

  // Companion RQ tag/seq → user
  rivet_cdc_sync_bus #(.WIDTH(6)) u_sync_rq_seq (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(rq_seq_p), .dst_o(pcie_rq_seq_num0)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_rq_seq_v (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(rq_seq_vld_p), .dst_o(pcie_rq_seq_num_vld0)
  );
  rivet_cdc_sync_bus #(.WIDTH(10)) u_sync_rq_tag (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(rq_tag_p), .dst_o(pcie_rq_tag0)
  );
  rivet_cdc_sync_bus #(.WIDTH(1)) u_sync_rq_tag_v (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(rq_tag_vld_p), .dst_o(pcie_rq_tag_vld0)
  );
  assign pcie_rq_tag1     = '0;
  assign pcie_rq_tag_vld1 = 1'b0;
  rivet_cdc_sync_bus #(.WIDTH(4)) u_sync_rq_tag_av (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(rq_tag_av_p), .dst_o(pcie_rq_tag_av)
  );

  // These sources send 64-bit beats. The link layer needs full ones.
  logic [TL_W-1:0] cfg_txp_d, msi_txp_d, cc_txp_d;
  logic [TL_K-1:0] cfg_txp_k, msi_txp_k, cc_txp_k;
  logic            cfg_txp_l, msi_txp_l, cc_txp_l;
  logic            cfg_txp_v, msi_txp_v, cc_txp_v;
  logic            cfg_txp_r, msi_txp_r, cc_txp_r;

  rivet_tl_tx_pack #(.DATA_W(TL_W)) u_cfg_tx_pack (
    .clk_i      (pclk),
    .rst_ni     (pclk_rst_sync_n),
    .s_tdata_i  (cfg_tx_d),
    .s_tkeep_i  (cfg_tx_k),
    .s_tlast_i  (cfg_tx_l),
    .s_tvalid_i (cfg_tx_v),
    .s_tready_o (cfg_tx_r),
    .m_tdata_o  (cfg_txp_d),
    .m_tkeep_o  (cfg_txp_k),
    .m_tlast_o  (cfg_txp_l),
    .m_tvalid_o (cfg_txp_v),
    .m_tready_i (cfg_txp_r)
  );

  rivet_tl_tx_pack #(.DATA_W(TL_W)) u_msi_tx_pack (
    .clk_i      (pclk),
    .rst_ni     (pclk_rst_sync_n),
    .s_tdata_i  (msi_tx_d),
    .s_tkeep_i  (msi_tx_k),
    .s_tlast_i  (msi_tx_l),
    .s_tvalid_i (msi_tx_v),
    .s_tready_o (msi_tx_r),
    .m_tdata_o  (msi_txp_d),
    .m_tkeep_o  (msi_txp_k),
    .m_tlast_o  (msi_txp_l),
    .m_tvalid_o (msi_txp_v),
    .m_tready_i (msi_txp_r)
  );

  rivet_tl_tx_pack #(.DATA_W(TL_W)) u_cc_tx_pack (
    .clk_i      (pclk),
    .rst_ni     (pclk_rst_sync_n),
    .s_tdata_i  (cc_tx_d),
    .s_tkeep_i  (cc_tx_k),
    .s_tlast_i  (cc_tx_l),
    .s_tvalid_i (cc_tx_v),
    .s_tready_o (cc_tx_r),
    .m_tdata_o  (cc_txp_d),
    .m_tkeep_o  (cc_txp_k),
    .m_tlast_o  (cc_txp_l),
    .m_tvalid_o (cc_txp_v),
    .m_tready_i (cc_txp_r)
  );

  rivet_tl_tx_mux #(.DATA_W(TL_W)) u_tx_mux (
    .clk_i        (pclk),
    .rst_ni       (pclk_rst_sync_n),
    .cfg_tdata_i  (cfg_txp_d),
    .cfg_tkeep_i  (cfg_txp_k),
    .cfg_tlast_i  (cfg_txp_l),
    .cfg_tvalid_i (cfg_txp_v),
    .cfg_tready_o (cfg_txp_r),
    .msi_tdata_i  (msi_txp_d),
    .msi_tkeep_i  (msi_txp_k),
    .msi_tlast_i  (msi_txp_l),
    .msi_tvalid_i (msi_txp_v),
    .msi_tready_o (msi_txp_r),
    .cc_tdata_i   (cc_txp_d),
    .cc_tkeep_i   (cc_txp_k),
    .cc_tlast_i   (cc_txp_l),
    .cc_tvalid_i  (cc_txp_v),
    .cc_tready_o  (cc_txp_r),
    .rq_tdata_i   (rq_tx_d),
    .rq_tkeep_i   (rq_tx_k),
    .rq_tlast_i   (rq_tx_l),
    .rq_tvalid_i  (rq_tx_v),
    .rq_tready_o  (rq_tx_r),
    .m_tdata_o    (tlm_tx_tdata),
    .m_tkeep_o    (tlm_tx_tkeep),
    .m_tlast_o    (tlm_tx_tlast),
    .m_tvalid_o   (tlm_tx_tvalid),
    .m_tready_i   (tlm_tx_tready)
  );

  // One register stage between the source arbiter and the credit gate: the
  // header of what the mux picked is decoded here, before the stage, and the
  // gate compares the result with the credit limits after it.
  rivet_tl_tx_slice #(
    .DATA_W (TL_W + 14),
    .KEEP_W (TL_K)
  ) u_tl_tx_slice (
    .clk_i      (pclk),
    .rst_ni     (pclk_rst_sync_n),
    .s_tdata_i  ({tlm_tx_cls, tlm_tx_need, tlm_tx_tdata}),
    .s_tkeep_i  (tlm_tx_tkeep),
    .s_tlast_i  (tlm_tx_tlast),
    .s_tvalid_i (tlm_tx_tvalid),
    .s_tready_o (tlm_tx_tready),
    .m_tdata_o  ({tls_tx_cls, tls_tx_need, tls_tx_tdata}),
    .m_tkeep_o  (tls_tx_tkeep),
    .m_tlast_o  (tls_tx_tlast),
    .m_tvalid_o (tls_tx_tvalid),
    .m_tready_i (tls_tx_tready)
  );

  // A TLP leaves for the DLL only when the partner's credits cover it.
  rivet_tl_fc_gate #(
    .DATA_W (TL_W),
    .KEEP_W (TL_K)
  ) u_tl_fc_gate (
    .clk_i      (pclk),
    .rst_ni     (pclk_rst_sync_n),
    .fc_i       (dll_to_tl_fc),
    .link_up_i  (link_up),
    .s_tdata_i  (tls_tx_tdata),
    .s_tkeep_i  (tls_tx_tkeep),
    .s_tlast_i  (tls_tx_tlast),
    .s_tvalid_i (tls_tx_tvalid),
    .s_tready_o (tls_tx_tready),
    .s_cls_i    (tls_tx_cls),
    .s_need_i   (tls_tx_need),
    .m_tdata_o  (tl_tx_tdata),
    .m_tkeep_o  (tl_tx_tkeep),
    .m_tlast_o  (tl_tx_tlast),
    .m_tvalid_o (tl_tx_tvalid),
    .m_tready_i (tl_tx_tready)
  );

  rivet_tl_credit u_tl_credit (
    .clk_i               (pclk),
    .rst_ni              (pclk_rst_sync_n),
    .rx_accept_i         (cr_rx_acc),
    .rx_hdr0_i           (cr_rx_h0),
    .rx_len_dw_i         (cr_rx_len),
    .tx_accept_i         (cr_tx_acc),
    .tx_hdr0_i           (cr_tx_h0),
    .tx_len_dw_i         (cr_tx_len),
    .free_ph_o           (cr_free_ph),
    .free_pd_o           (cr_free_pd),
    .free_nph_o          (cr_free_nph),
    .free_npd_o          (cr_free_npd),
    .free_cplh_o         (cr_free_cplh),
    .free_cpld_o         (cr_free_cpld),
    .free_ph_amt_o       (cr_free_ph_a),
    .free_pd_amt_o       (cr_free_pd_a),
    .free_nph_amt_o      (cr_free_nph_a),
    .free_npd_amt_o      (cr_free_npd_a),
    .free_cplh_amt_o     (cr_free_cplh_a),
    .free_cpld_amt_o     (cr_free_cpld_a),
    .consume_ph_o        (cr_cons_ph),
    .consume_pd_o        (cr_cons_pd),
    .consume_nph_o       (cr_cons_nph),
    .consume_npd_o       (cr_cons_npd),
    .consume_cplh_o      (cr_cons_cplh),
    .consume_cpld_o      (cr_cons_cpld),
    .consume_ph_amt_o    (cr_cons_ph_a),
    .consume_pd_amt_o    (cr_cons_pd_a),
    .consume_nph_amt_o   (cr_cons_nph_a),
    .consume_npd_amt_o   (cr_cons_npd_a),
    .consume_cplh_amt_o  (cr_cons_cplh_a),
    .consume_cpld_amt_o  (cr_cons_cpld_a)
  );

  rivet_tl_fc_stub u_tl_fc (
    .clk_i              (pclk),
    .rst_ni             (pclk_rst_sync_n),
    .free_ph_i          (cr_free_ph),
    .free_pd_i          (cr_free_pd),
    .free_nph_i         (cr_free_nph),
    .free_npd_i         (cr_free_npd),
    .free_cplh_i        (cr_free_cplh),
    .free_cpld_i        (cr_free_cpld),
    .free_ph_amt_i      (cr_free_ph_a),
    .free_pd_amt_i      (cr_free_pd_a),
    .free_nph_amt_i     (cr_free_nph_a),
    .free_npd_amt_i     (cr_free_npd_a),
    .free_cplh_amt_i    (cr_free_cplh_a),
    .free_cpld_amt_i    (cr_free_cpld_a),
    .consume_ph_i       (cr_cons_ph),
    .consume_pd_i       (cr_cons_pd),
    .consume_nph_i      (cr_cons_nph),
    .consume_npd_i      (cr_cons_npd),
    .consume_cplh_i     (cr_cons_cplh),
    .consume_cpld_i     (cr_cons_cpld),
    .consume_ph_amt_i   (cr_cons_ph_a),
    .consume_pd_amt_i   (cr_cons_pd_a),
    .consume_nph_amt_i  (cr_cons_nph_a),
    .consume_npd_amt_i  (cr_cons_npd_a),
    .consume_cplh_amt_i (cr_cons_cplh_a),
    .consume_cpld_amt_i (cr_cons_cpld_a),
    .tl_to_dll_fc_o     (tl_to_dll_fc),
    .dll_to_tl_fc_i     (dll_to_tl_fc)
  );


  rivet_dll #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH),
    .TL_DATA_W       (TL_W),
    .TX_DATA_W       (TL_W)
  ) u_dll (
    .pclk_i         (pclk),
    .rst_ni         (pclk_rst_sync_n),
    .dll_tx_beat_o  (dll_tx_beat),
    .dll_tx_valid_o (dll_tx_valid),
    .dll_tx_ready_i (dll_tx_ready),
    .dll_rx_beat_i  (dll_rx_beat),
    .dll_rx_valid_i (dll_rx_valid),
    .dll_rx_ready_o (dll_rx_ready),
    .mac_to_dll_sb_i (mac_to_dll_sb),
    .mps_i          (max_payload),
    .pm_d3hot_i     (pm_d3hot),
    .pm_l23_req_i   (pme_to_ack),
    .pm_enter_l1_o  (pm_enter_l1),
    .pm_enter_l23_o (pm_enter_l23),
    .dll_to_mac_sb_o (dll_to_mac_sb),
    .tl_to_dll_fc_i (tl_to_dll_fc),
    .dll_to_tl_fc_o (dll_to_tl_fc),
    .tl_tx_tdata_i  (tl_tx_tdata),
    .tl_tx_tkeep_i  (tl_tx_tkeep),
    .tl_tx_tlast_i  (tl_tx_tlast),
    .tl_tx_tvalid_i (tl_tx_tvalid),
    .tl_tx_tready_o (tl_tx_tready),
    .tl_rx_tdata_o  (tl_rx_tdata),
    .tl_rx_tkeep_o  (tl_rx_tkeep),
    .tl_rx_tlast_o  (tl_rx_tlast),
    .tl_rx_tvalid_o (tl_rx_tvalid),
    .tl_rx_tready_i (tl_rx_tready),
    .tl_rx_seq_o    (),
    .tl_rx_abort_o  (tl_rx_abort),
    .tl_rx_malf_o   (tl_rx_malf),
    .dbg_event_o    (dbg_dl_event_o),
    .cor_err_o      (dll_cor_err_raw)
  );

  // PG213 tfc / cfg_fc on pclk, then sync to user_clk
  logic [3:0]  tfc_nph_p, tfc_npd_p;
  logic [2:0]  cfg_fc_sel_p;
  logic [7:0]  cfg_fc_ph_p, cfg_fc_nph_p, cfg_fc_cplh_p;
  logic [11:0] cfg_fc_pd_p, cfg_fc_npd_p, cfg_fc_cpld_p;

  assign tfc_nph_p = dll_to_tl_fc.tx_gate_ready
      ? rivet_fc_tfc_scale({4'h0, dll_to_tl_fc.av.nph}, dll_to_tl_fc.av.nph_inf)
      : 4'h0;
  assign tfc_npd_p = dll_to_tl_fc.tx_gate_ready
      ? rivet_fc_tfc_scale(dll_to_tl_fc.av.npd, dll_to_tl_fc.av.npd_inf)
      : 4'h0;

  rivet_cdc_sync_bus #(.WIDTH(3)) u_sync_fc_sel (
    .dst_clk_i(pclk), .dst_rst_ni(pclk_rst_sync_n),
    .src_i(cfg_fc_sel), .dst_o(cfg_fc_sel_p)
  );
  rivet_cdc_sync_bus #(.WIDTH(4)) u_sync_tfc_nph (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(tfc_nph_p), .dst_o(pcie_tfc_nph_av)
  );
  rivet_cdc_sync_bus #(.WIDTH(4)) u_sync_tfc_npd (
    .dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n),
    .src_i(tfc_npd_p), .dst_o(pcie_tfc_npd_av)
  );

  always_comb begin
    cfg_fc_ph_p   = '0;
    cfg_fc_pd_p   = '0;
    cfg_fc_nph_p  = '0;
    cfg_fc_npd_p  = '0;
    cfg_fc_cplh_p = '0;
    cfg_fc_cpld_p = '0;
    unique case (cfg_fc_sel_p)
      RIVET_CFG_FC_SEL_RX_AVAIL: begin
        cfg_fc_ph_p   = tl_to_dll_fc.ca.ph_inf   ? 8'h00  : tl_to_dll_fc.ca.ph;
        cfg_fc_pd_p   = tl_to_dll_fc.ca.pd_inf   ? 12'h000 : tl_to_dll_fc.ca.pd;
        cfg_fc_nph_p  = tl_to_dll_fc.ca.nph_inf  ? 8'h00  : tl_to_dll_fc.ca.nph;
        cfg_fc_npd_p  = tl_to_dll_fc.ca.npd_inf  ? 12'h000 : tl_to_dll_fc.ca.npd;
        cfg_fc_cplh_p = tl_to_dll_fc.ca.cplh_inf ? 8'h00  : tl_to_dll_fc.ca.cplh;
        cfg_fc_cpld_p = tl_to_dll_fc.ca.cpld_inf ? 12'h000 : tl_to_dll_fc.ca.cpld;
      end
      RIVET_CFG_FC_SEL_RX_CONS: begin
        cfg_fc_ph_p = '0; cfg_fc_pd_p = '0; cfg_fc_nph_p = '0;
        cfg_fc_npd_p = '0; cfg_fc_cplh_p = '0; cfg_fc_cpld_p = '0;
      end
      RIVET_CFG_FC_SEL_TX_AVAIL: begin
        if (!dll_to_tl_fc.tx_gate_ready) begin
          cfg_fc_ph_p = '0; cfg_fc_pd_p = '0; cfg_fc_nph_p = '0;
          cfg_fc_npd_p = '0; cfg_fc_cplh_p = '0; cfg_fc_cpld_p = '0;
        end else begin
          cfg_fc_ph_p   = dll_to_tl_fc.av.ph_inf   ? RIVET_CFG_FC_HDR_INF_TX_AV  : dll_to_tl_fc.av.ph;
          cfg_fc_pd_p   = dll_to_tl_fc.av.pd_inf   ? RIVET_CFG_FC_DATA_INF_TX_AV : dll_to_tl_fc.av.pd;
          cfg_fc_nph_p  = dll_to_tl_fc.av.nph_inf  ? RIVET_CFG_FC_HDR_INF_TX_AV  : dll_to_tl_fc.av.nph;
          cfg_fc_npd_p  = dll_to_tl_fc.av.npd_inf  ? RIVET_CFG_FC_DATA_INF_TX_AV : dll_to_tl_fc.av.npd;
          cfg_fc_cplh_p = dll_to_tl_fc.av.cplh_inf ? RIVET_CFG_FC_HDR_INF_TX_AV  : dll_to_tl_fc.av.cplh;
          cfg_fc_cpld_p = dll_to_tl_fc.av.cpld_inf ? RIVET_CFG_FC_DATA_INF_TX_AV : dll_to_tl_fc.av.cpld;
        end
      end
      RIVET_CFG_FC_SEL_TX_LIMIT: begin
        cfg_fc_ph_p   = dll_to_tl_fc.cl.ph_inf   ? 8'h00  : dll_to_tl_fc.cl.ph;
        cfg_fc_pd_p   = dll_to_tl_fc.cl.pd_inf   ? 12'h000 : dll_to_tl_fc.cl.pd;
        cfg_fc_nph_p  = dll_to_tl_fc.cl.nph_inf  ? 8'h00  : dll_to_tl_fc.cl.nph;
        cfg_fc_npd_p  = dll_to_tl_fc.cl.npd_inf  ? 12'h000 : dll_to_tl_fc.cl.npd;
        cfg_fc_cplh_p = dll_to_tl_fc.cl.cplh_inf ? 8'h00  : dll_to_tl_fc.cl.cplh;
        cfg_fc_cpld_p = dll_to_tl_fc.cl.cpld_inf ? 12'h000 : dll_to_tl_fc.cl.cpld;
      end
      RIVET_CFG_FC_SEL_TX_CONS: begin
        cfg_fc_ph_p   = dll_to_tl_fc.cl.ph_inf   ? 8'h00  : dll_to_tl_fc.cc.ph;
        cfg_fc_pd_p   = dll_to_tl_fc.cl.pd_inf   ? 12'h000 : dll_to_tl_fc.cc.pd;
        cfg_fc_nph_p  = dll_to_tl_fc.cl.nph_inf  ? 8'h00  : dll_to_tl_fc.cc.nph;
        cfg_fc_npd_p  = dll_to_tl_fc.cl.npd_inf  ? 12'h000 : dll_to_tl_fc.cc.npd;
        cfg_fc_cplh_p = dll_to_tl_fc.cl.cplh_inf ? 8'h00  : dll_to_tl_fc.cc.cplh;
        cfg_fc_cpld_p = dll_to_tl_fc.cl.cpld_inf ? 12'h000 : dll_to_tl_fc.cc.cpld;
      end
      default: ;
    endcase
  end

  rivet_cdc_sync_bus #(.WIDTH(8))  u_sync_fc_ph   (.dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n), .src_i(cfg_fc_ph_p),   .dst_o(cfg_fc_ph));
  rivet_cdc_sync_bus #(.WIDTH(12)) u_sync_fc_pd   (.dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n), .src_i(cfg_fc_pd_p),   .dst_o(cfg_fc_pd));
  rivet_cdc_sync_bus #(.WIDTH(8))  u_sync_fc_nph  (.dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n), .src_i(cfg_fc_nph_p),  .dst_o(cfg_fc_nph));
  rivet_cdc_sync_bus #(.WIDTH(12)) u_sync_fc_npd  (.dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n), .src_i(cfg_fc_npd_p),  .dst_o(cfg_fc_npd));
  rivet_cdc_sync_bus #(.WIDTH(8))  u_sync_fc_cplh (.dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n), .src_i(cfg_fc_cplh_p), .dst_o(cfg_fc_cplh));
  rivet_cdc_sync_bus #(.WIDTH(12)) u_sync_fc_cpld (.dst_clk_i(user_clk), .dst_rst_ni(user_rst_sync_n), .src_i(cfg_fc_cpld_p), .dst_o(cfg_fc_cpld));

  rivet_mac #(
    .MODE              (MODE),
    .GEN               (GEN),
    .SPEED_CHANGE_EN   (SPEED_CHANGE_EN),
    .LANES             (LANES),
    .PIPE_DATA_WIDTH   (PIPE_DATA_WIDTH),
    .LTSSM_TIMER_SCALE (LTSSM_TIMER_SCALE),
    .N_TS1_POLLING     (N_TS1_POLLING)
  ) u_mac (
    .pclk_i                  (pclk),
    .rst_ni                  (pclk_rst_sync_n),
    .dll_tx_beat_i           (dll_tx_beat),
    .dll_tx_valid_i          (dll_tx_valid),
    .dll_tx_ready_o          (dll_tx_ready),
    .dll_rx_beat_o           (dll_rx_beat),
    .dll_rx_valid_o          (dll_rx_valid),
    .dll_rx_ready_i          (dll_rx_ready),
    .mac_to_dll_sb_o         (mac_to_dll_sb),
    .dll_to_mac_sb_i         (dll_to_mac_sb),
    .ext_synch_i             (ext_synch),
    .pm_enter_l1_i           (pm_enter_l1),
    .pm_enter_l23_i          (pm_enter_l23),
    .ltssm_state_o           (ltssm_state),
    .link_up_o               (link_up),
    .pipe_txdata_o           (pipe_txdata),
    .pipe_txdatak_o          (pipe_txdatak),
    .pipe_txdata_valid_o     (pipe_txdata_valid),
    .pipe_txstart_block_o    (pipe_txstart_block),
    .pipe_txsync_header_o    (pipe_txsync_header),
    .pipe_rxdata_i           (pipe_rxdata),
    .pipe_rxdatak_i          (pipe_rxdatak),
    .pipe_rxdata_valid_i     (pipe_rxdata_valid),
    .pipe_rxstart_block_i    (pipe_rxstart_block),
    .pipe_rxsync_header_i    (pipe_rxsync_header),
    .pipe_txdetectrx_o       (pipe_txdetectrx),
    .pipe_txelecidle_o       (pipe_txelecidle),
    .pipe_txcompliance_o     (pipe_txcompliance),
    .pipe_rxpolarity_o       (pipe_rxpolarity),
    .pipe_powerdown_o        (pipe_powerdown),
    .pipe_rate_o             (pipe_rate),
    .pipe_rxvalid_i          (pipe_rxvalid),
    .pipe_phystatus_i        (pipe_phystatus),
    .pipe_phystatus_rst_i    (pipe_phystatus_rst),
    .pipe_rxelecidle_i       (pipe_rxelecidle),
    .pipe_rxstatus_i         (pipe_rxstatus),
    .pipe_txmargin_o         (pipe_txmargin),
    .pipe_txswing_o          (pipe_txswing),
    .pipe_txdeemph_o         (pipe_txdeemph),
    .pipe_txeq_ctrl_o        (pipe_txeq_ctrl),
    .pipe_txeq_preset_o      (pipe_txeq_preset),
    .pipe_txeq_coeff_o       (pipe_txeq_coeff),
    .pipe_txeq_fs_i          (pipe_txeq_fs),
    .pipe_txeq_lf_i          (pipe_txeq_lf),
    .pipe_txeq_new_coeff_i   (pipe_txeq_new_coeff),
    .pipe_txeq_done_i        (pipe_txeq_done),
    .pipe_rxeq_ctrl_o        (pipe_rxeq_ctrl),
    .pipe_rxeq_txpreset_o    (pipe_rxeq_txpreset),
    .pipe_rxeq_preset_sel_i  (pipe_rxeq_preset_sel),
    .pipe_rxeq_new_txcoeff_i (pipe_rxeq_new_txcoeff),
    .pipe_rxeq_adapt_done_i  (pipe_rxeq_adapt_done),
    .pipe_rxeq_done_i        (pipe_rxeq_done),
    .pipe_as_mac_in_detect_o (pipe_as_mac_in_detect),
    .pipe_as_cdr_hold_req_o  (pipe_as_cdr_hold_req),
    .pipe_as_mac_in_L0_o     (pipe_as_mac_in_L0),
    .pipe_cfg_rx_pm_state_o  (pipe_cfg_rx_pm_state),
    .rx_err_o                (mac_rx_err)
  );

  assign cfg_ltssm_state = ltssm_state;

  logic _unused_tie;
  assign _unused_tie = dll_tx_ready ^ dll_rx_valid ^
                       (|mac_to_dll_sb) ^
                       user_rst_init_n ^ pclk_rst_init_n;

  // Error Messages (6.2.5, Figure 6-2), with Role-Based Error Reporting
  // (6.2.3.2.4): an Unexpected or poisoned Completion, and a UR to a
  // non-posted request, are Advisory Non-Fatal and reported as ERR_COR. One
  // Message of each kind is held until rivet_tl_cfg sends it.
  logic ev_cor, ev_nf, ev_fatal;
  assign ev_cor   = cor_detected || aer_set_cor || rc_unexp || rc_poison ||
                    ((ur_event || poison_cfg) && err_en[3]);
  assign ev_nf    = aer_set_nf || poison_cq || (ur_posted && (err_en[3] || err_en[4]));
  assign ev_fatal = malformed_cq;
  always_ff @(posedge pclk or negedge pclk_rst_sync_n) begin
    if (!pclk_rst_sync_n)
      err_msg_pend_q <= 3'b000;
    else if (cfg_soft_rst)
      err_msg_pend_q <= 3'b000;
    else begin
      err_msg_pend_q <= err_msg_pend_q & ~err_msg_ack;
      if (ev_cor && err_en[0])
        err_msg_pend_q[0] <= 1'b1;
      if (ev_nf && (err_en[1] || err_en[4]))
        err_msg_pend_q[1] <= 1'b1;
      if (ev_fatal && (err_en[2] || err_en[4]))
        err_msg_pend_q[2] <= 1'b1;
    end
  end

endmodule : rivet_pcie_ctrl

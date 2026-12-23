// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Simulation / FPGA-shell Endpoint: local Vivado pcie_phy_0 (PG239) +
// rivet_pcie_ctrl on PIPE with a 16- or 32-in-64 pad. Proprietary IP is not in
// git; instantiate only when RIVET_PG239_EX / compile paths provide pcie_phy_0.
// The app is 64 bits wide. At AXI_DATA_WIDTH=128 (Gen3) CQ and CC keep the
// 64-bit layout in the low half of the beat; RQ and RC go through adapters.

`timescale 1ps/1ps

module rivet_pg239_ep #(
  parameter int unsigned MODE              = 0, // rivet_pkg::RIVET_MODE_*
  parameter int unsigned GEN               = 2,
  parameter bit          SPEED_CHANGE_EN   = 1'b1,
  parameter int unsigned LANES             = 4,
  parameter int unsigned PIPE_DATA_WIDTH   = 16,
  parameter int unsigned PHY_DATA_WIDTH    = 64,
  parameter int unsigned AXI_DATA_WIDTH    = rivet_pkg::rivet_axi_data_width(GEN),
  parameter int unsigned LTSSM_TIMER_SCALE = 500,
  parameter int unsigned N_TS1_POLLING     = 32
) (
  input  logic                 sys_clk_p,
  input  logic                 sys_clk_n,
  input  logic                 sys_rst_n,

  output logic [LANES-1:0]     pci_exp_txp,
  output logic [LANES-1:0]     pci_exp_txn,
  input  logic [LANES-1:0]     pci_exp_rxp,
  input  logic [LANES-1:0]     pci_exp_rxn,

  output logic                 phy_ready,     // ~phy_phystatus_rst
  output logic                 link_up,
  output logic [5:0]           cfg_ltssm_state,
  output logic                 pipe_clk_o,
  output logic                 user_clk_o
);

  logic sys_clk;
  logic sys_clk_gt;
  logic sys_clk_bufg;
  logic pipe_clk;
  logic user_clk;
  logic core_clk;
  logic mcap_clk;
  logic phy_phystatus_rst;
  logic [LANES-1:0] gt_gtpowergood;

  // PG239-wide PIPE
  logic [PHY_DATA_WIDTH*LANES-1:0] phy_txdata;
  logic [2*LANES-1:0]              phy_txdatak;
  logic [LANES-1:0]                phy_txdata_valid;
  logic [LANES-1:0]                phy_txstart_block;
  logic [2*LANES-1:0]              phy_txsync_header;
  logic [PHY_DATA_WIDTH*LANES-1:0] phy_rxdata;
  logic [2*LANES-1:0]              phy_rxdatak;
  logic [LANES-1:0]                phy_rxdata_valid;
  logic [2*LANES-1:0]              phy_rxstart_block;
  logic [2*LANES-1:0]              phy_rxsync_header;
  logic                            phy_txdetectrx;
  logic [LANES-1:0]                phy_txelecidle;
  logic [LANES-1:0]                phy_txcompliance;
  logic [LANES-1:0]                phy_rxpolarity;
  logic [1:0]                      phy_powerdown;
  logic [2:0]                      phy_rate_mac;
  logic [LANES-1:0]                phy_rxvalid;
  logic [LANES-1:0]                phy_phystatus;
  logic [LANES-1:0]                phy_rxelecidle;
  logic [3*LANES-1:0]              phy_rxstatus;
  logic [2:0]                      phy_txmargin;
  logic                            phy_txswing;
  logic                            phy_txdeemph;
  logic [2*LANES-1:0]              phy_txeq_ctrl;
  logic [4*LANES-1:0]              phy_txeq_preset;
  logic [6*LANES-1:0]              phy_txeq_coeff;
  logic [5:0]                      phy_txeq_fs;
  logic [5:0]                      phy_txeq_lf;
  logic [18*LANES-1:0]             phy_txeq_new_coeff;
  logic [LANES-1:0]                phy_txeq_done;
  logic [2*LANES-1:0]              phy_rxeq_ctrl;
  logic [4*LANES-1:0]              phy_rxeq_txpreset;
  logic [LANES-1:0]                phy_rxeq_preset_sel;
  logic [18*LANES-1:0]             phy_rxeq_new_txcoeff;
  logic [LANES-1:0]                phy_rxeq_adapt_done;
  logic [LANES-1:0]                phy_rxeq_done;
  logic                            as_mac_in_detect;
  logic                            as_cdr_hold_req;

  // Rivet PIPE
  logic [PIPE_DATA_WIDTH*LANES-1:0] mac_txdata;
  logic [2*LANES-1:0]               mac_txdatak;
  logic [PIPE_DATA_WIDTH*LANES-1:0] mac_rxdata;
  logic [2*LANES-1:0]               mac_rxdatak;

  logic [LANES-1:0] pipe_phystatus_rst_bus;

  IBUFDS_GTE4 u_refclk (
    .O     (sys_clk_gt),
    .ODIV2 (sys_clk),
    .I     (sys_clk_p),
    .CEB   (1'b0),
    .IB    (sys_clk_n)
  );

  BUFG_GT u_bufg_ref (
    .CE     (gt_gtpowergood[0]),
    .CEMASK (1'b0),
    .CLR    (1'b0),
    .CLRMASK(1'b0),
    .DIV    (3'd0),
    .I      (sys_clk),
    .O      (sys_clk_bufg)
  );

  assign phy_ready            = ~phy_phystatus_rst;
  assign pipe_phystatus_rst_bus = {LANES{phy_phystatus_rst}};
  assign pipe_clk_o           = pipe_clk;
  assign user_clk_o           = user_clk;

  pcie_phy_0 u_phy (
    .phy_refclk         (sys_clk_bufg),
    .phy_gtrefclk       (sys_clk_gt),
    .phy_rst_n          (sys_rst_n),
    .phy_userclk        (user_clk),
    .phy_mcapclk        (mcap_clk),
    .phy_pclk           (pipe_clk),
    .phy_coreclk        (core_clk),

    .phy_rxp            (pci_exp_rxp),
    .phy_rxn            (pci_exp_rxn),
    .phy_txp            (pci_exp_txp),
    .phy_txn            (pci_exp_txn),

    .phy_txdata         (phy_txdata),
    .phy_txdatak        (phy_txdatak),
    .phy_txdata_valid   (phy_txdata_valid),
    .phy_txstart_block  (phy_txstart_block),
    .phy_txsync_header  (phy_txsync_header),
    .phy_rxdata         (phy_rxdata),
    .phy_rxdatak        (phy_rxdatak),
    .phy_rxdata_valid   (phy_rxdata_valid),
    .phy_rxstart_block  (phy_rxstart_block),
    .phy_rxsync_header  (phy_rxsync_header),

    .phy_txdetectrx     (phy_txdetectrx),
    .phy_txelecidle     (phy_txelecidle),
    .phy_txcompliance   (phy_txcompliance),
    .phy_rxpolarity     (phy_rxpolarity),
    .phy_powerdown      (phy_powerdown),
    .phy_rate           (phy_rate_mac[1:0]),

    .phy_rxvalid        (phy_rxvalid),
    .phy_phystatus      (phy_phystatus),
    .phy_phystatus_rst  (phy_phystatus_rst),
    .phy_rxelecidle     (phy_rxelecidle),
    .phy_rxstatus       (phy_rxstatus),

    .phy_txmargin       (phy_txmargin),
    .phy_txswing        (phy_txswing),
    .phy_txdeemph       (phy_txdeemph),

    .phy_txeq_ctrl      (phy_txeq_ctrl),
    .phy_txeq_preset    (phy_txeq_preset),
    .phy_txeq_coeff     (phy_txeq_coeff),
    .phy_txeq_fs        (phy_txeq_fs),
    .phy_txeq_lf        (phy_txeq_lf),
    .phy_txeq_new_coeff (phy_txeq_new_coeff),
    .phy_txeq_done      (phy_txeq_done),

    .phy_rxeq_ctrl        (phy_rxeq_ctrl),
    .phy_rxeq_txpreset    (phy_rxeq_txpreset),
    .phy_rxeq_preset_sel  (phy_rxeq_preset_sel),
    .phy_rxeq_new_txcoeff (phy_rxeq_new_txcoeff),
    .phy_rxeq_done        (phy_rxeq_done),
    .phy_rxeq_adapt_done  (phy_rxeq_adapt_done),

    .gt_gtpowergood     (gt_gtpowergood),
    .as_mac_in_detect   (as_mac_in_detect),
    .as_cdr_hold_req    (as_cdr_hold_req)
  );

  rivet_pipe_pg239_pad #(
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH),
    .PHY_DATA_WIDTH  (PHY_DATA_WIDTH)
  ) u_pad (
    .mac_txdata  (mac_txdata),
    .mac_txdatak (mac_txdatak),
    .mac_rxdata  (mac_rxdata),
    .mac_rxdatak (mac_rxdatak),
    .phy_txdata  (phy_txdata),
    .phy_txdatak (phy_txdatak),
    .phy_rxdata  (phy_rxdata),
    .phy_rxdatak (phy_rxdatak)
  );

  // CQ/CC/RQ/RC wires for dual-role app (completer + bus master)
  logic [63:0] cq_tdata, cc_tdata, rq_tdata, rc_tdata;
  logic [1:0]  cq_tkeep, cc_tkeep, rq_tkeep, rc_tkeep;
  logic        cq_tlast, cq_tvalid, cq_tready;
  logic        cc_tlast, cc_tvalid;
  logic [3:0]  cc_tready, rq_tready;
  logic        rq_tlast, rq_tvalid;
  logic        rc_tlast, rc_tvalid, rc_tready;
  logic [87:0] cq_tuser;
  logic [32:0] cc_tuser;
  logic [84:0] rq_tuser;
  logic [74:0] rc_tuser;

  // Controller side of the user port
  localparam int unsigned AXI_KEEP_WIDTH = AXI_DATA_WIDTH / 32;
  logic [AXI_DATA_WIDTH-1:0] ctl_cq_tdata, ctl_rq_tdata, ctl_rc_tdata;
  logic [AXI_KEEP_WIDTH-1:0] ctl_cq_tkeep, ctl_rq_tkeep, ctl_rc_tkeep;
  logic                      ctl_cq_tlast, ctl_cq_tvalid;
  logic [87:0]               ctl_cq_tuser;
  logic                      ctl_rq_tlast, ctl_rq_tvalid;
  logic [3:0]                ctl_rq_tready;
  logic [84:0]               ctl_rq_tuser;
  logic                      ctl_rc_tlast, ctl_rc_tvalid, ctl_rc_tready;
  logic [74:0]               ctl_rc_tuser;

  assign cq_tdata  = ctl_cq_tdata[63:0];
  assign cq_tkeep  = ctl_cq_tkeep[1:0];
  assign cq_tlast  = ctl_cq_tlast;
  assign cq_tvalid = ctl_cq_tvalid;
  assign cq_tuser  = ctl_cq_tuser;

  if (AXI_DATA_WIDTH == 64) begin : g_axi64
    assign ctl_rq_tdata  = rq_tdata;
    assign ctl_rq_tkeep  = rq_tkeep;
    assign ctl_rq_tlast  = rq_tlast;
    assign ctl_rq_tvalid = rq_tvalid;
    assign ctl_rq_tuser  = rq_tuser;
    assign rq_tready     = ctl_rq_tready;
    assign rc_tdata      = ctl_rc_tdata;
    assign rc_tkeep      = ctl_rc_tkeep;
    assign rc_tlast      = ctl_rc_tlast;
    assign rc_tvalid     = ctl_rc_tvalid;
    assign rc_tuser      = ctl_rc_tuser;
    assign ctl_rc_tready = rc_tready;
  end else begin : g_axi_wide
    logic rq_ready;
    assign rq_tready = {4{rq_ready}};
    axis_adapter #(
      .S_DATA_WIDTH (64),
      .S_KEEP_WIDTH (2),
      .M_DATA_WIDTH (AXI_DATA_WIDTH),
      .M_KEEP_WIDTH (AXI_KEEP_WIDTH),
      .USER_WIDTH   (85)
    ) u_rq_up (
      .clk           (user_clk),
      .rst           (phy_phystatus_rst | ~sys_rst_n),
      .s_axis_tdata  (rq_tdata),
      .s_axis_tkeep  (rq_tkeep),
      .s_axis_tvalid (rq_tvalid),
      .s_axis_tready (rq_ready),
      .s_axis_tlast  (rq_tlast),
      .s_axis_tid    ('0),
      .s_axis_tdest  ('0),
      .s_axis_tuser  (rq_tuser),
      .m_axis_tdata  (ctl_rq_tdata),
      .m_axis_tkeep  (ctl_rq_tkeep),
      .m_axis_tvalid (ctl_rq_tvalid),
      .m_axis_tready (ctl_rq_tready[0]),
      .m_axis_tlast  (ctl_rq_tlast),
      .m_axis_tid    (),
      .m_axis_tdest  (),
      .m_axis_tuser  (ctl_rq_tuser)
    );
    axis_adapter #(
      .S_DATA_WIDTH (AXI_DATA_WIDTH),
      .S_KEEP_WIDTH (AXI_KEEP_WIDTH),
      .M_DATA_WIDTH (64),
      .M_KEEP_WIDTH (2),
      .USER_WIDTH   (75)
    ) u_rc_down (
      .clk           (user_clk),
      .rst           (phy_phystatus_rst | ~sys_rst_n),
      .s_axis_tdata  (ctl_rc_tdata),
      .s_axis_tkeep  (ctl_rc_tkeep),
      .s_axis_tvalid (ctl_rc_tvalid),
      .s_axis_tready (ctl_rc_tready),
      .s_axis_tlast  (ctl_rc_tlast),
      .s_axis_tid    ('0),
      .s_axis_tdest  ('0),
      .s_axis_tuser  (ctl_rc_tuser),
      .m_axis_tdata  (rc_tdata),
      .m_axis_tkeep  (rc_tkeep),
      .m_axis_tvalid (rc_tvalid),
      .m_axis_tready (rc_tready),
      .m_axis_tlast  (rc_tlast),
      .m_axis_tid    (),
      .m_axis_tdest  (),
      .m_axis_tuser  (rc_tuser)
    );
  end

  // Bus-master knobs (board may force for Class C/D; idle keeps Class A PIO-only)
  logic        bm_go, bm_do_wr, bm_do_rd, bm_busy, bm_done, bm_err;
  logic [31:0] bm_host_addr, bm_wr_data, bm_rd_data;

  initial begin
    bm_go        = 1'b0;
    bm_do_wr     = 1'b0;
    bm_do_rd     = 1'b0;
    bm_host_addr = 32'h0;
    bm_wr_data   = 32'h0;
  end

  rivet_ep_dual_app u_app (
    .clk_i            (user_clk),
    .rst_ni           (~phy_phystatus_rst & sys_rst_n),
    .m_axis_cq_tdata  (cq_tdata),
    .m_axis_cq_tkeep  (cq_tkeep),
    .m_axis_cq_tlast  (cq_tlast),
    .m_axis_cq_tvalid (cq_tvalid),
    .m_axis_cq_tready (cq_tready),
    .m_axis_cq_tuser  (cq_tuser),
    .s_axis_cc_tdata  (cc_tdata),
    .s_axis_cc_tkeep  (cc_tkeep),
    .s_axis_cc_tlast  (cc_tlast),
    .s_axis_cc_tvalid (cc_tvalid),
    .s_axis_cc_tready (cc_tready),
    .s_axis_cc_tuser  (cc_tuser),
    .s_axis_rq_tdata  (rq_tdata),
    .s_axis_rq_tkeep  (rq_tkeep),
    .s_axis_rq_tlast  (rq_tlast),
    .s_axis_rq_tvalid (rq_tvalid),
    .s_axis_rq_tready (rq_tready),
    .s_axis_rq_tuser  (rq_tuser),
    .m_axis_rc_tdata  (rc_tdata),
    .m_axis_rc_tkeep  (rc_tkeep),
    .m_axis_rc_tlast  (rc_tlast),
    .m_axis_rc_tvalid (rc_tvalid),
    .m_axis_rc_tready (rc_tready),
    .m_axis_rc_tuser  (rc_tuser),
    .bm_go_i          (bm_go),
    .bm_do_wr_i       (bm_do_wr),
    .bm_do_rd_i       (bm_do_rd),
    .bm_host_addr_i   (bm_host_addr),
    .bm_wr_data_i     (bm_wr_data),
    .bm_rd_data_o     (bm_rd_data),
    .bm_busy_o        (bm_busy),
    .bm_done_o        (bm_done),
    .bm_err_o         (bm_err)
  );

  rivet_pcie_ctrl #(
    .MODE              (MODE),
    .GEN               (GEN),
    .SPEED_CHANGE_EN   (SPEED_CHANGE_EN),
    .LANES             (LANES),
    .PIPE_DATA_WIDTH   (PIPE_DATA_WIDTH),
    .AXI_DATA_WIDTH    (AXI_DATA_WIDTH),
    .LTSSM_TIMER_SCALE (LTSSM_TIMER_SCALE),
    .N_TS1_POLLING     (N_TS1_POLLING)
  ) u_ctrl (
    .user_clk    (user_clk),
    .user_resetn (~phy_phystatus_rst & sys_rst_n),
    .pclk        (pipe_clk),
    .preset_n    (~phy_phystatus_rst & sys_rst_n),

    .m_axis_cq_tdata  (ctl_cq_tdata),
    .m_axis_cq_tkeep  (ctl_cq_tkeep),
    .m_axis_cq_tlast  (ctl_cq_tlast),
    .m_axis_cq_tvalid (ctl_cq_tvalid),
    .m_axis_cq_tready (cq_tready),
    .m_axis_cq_tuser  (ctl_cq_tuser),
    .s_axis_cc_tdata  (AXI_DATA_WIDTH'(cc_tdata)),
    .s_axis_cc_tkeep  (AXI_KEEP_WIDTH'(cc_tkeep)),
    .s_axis_cc_tlast  (cc_tlast),
    .s_axis_cc_tvalid (cc_tvalid),
    .s_axis_cc_tready (cc_tready),
    .s_axis_cc_tuser  (cc_tuser),
    .s_axis_rq_tdata  (ctl_rq_tdata),
    .s_axis_rq_tkeep  (ctl_rq_tkeep),
    .s_axis_rq_tlast  (ctl_rq_tlast),
    .s_axis_rq_tvalid (ctl_rq_tvalid),
    .s_axis_rq_tready (ctl_rq_tready),
    .s_axis_rq_tuser  (ctl_rq_tuser),
    .m_axis_rc_tdata  (ctl_rc_tdata),
    .m_axis_rc_tkeep  (ctl_rc_tkeep),
    .m_axis_rc_tlast  (ctl_rc_tlast),
    .m_axis_rc_tvalid (ctl_rc_tvalid),
    .m_axis_rc_tready (ctl_rc_tready),
    .m_axis_rc_tuser  (ctl_rc_tuser),

    .pcie_cq_np_req       (2'b01),
    .pcie_cq_np_req_count (),
    .pcie_rq_seq_num0     (),
    .pcie_rq_seq_num_vld0 (),
    .pcie_rq_tag0         (),
    .pcie_rq_tag_vld0     (),
    .pcie_rq_tag1         (),
    .pcie_rq_tag_vld1     (),
    .pcie_rq_tag_av       (),
    .pcie_tfc_nph_av      (),
    .pcie_tfc_npd_av      (),

    .cfg_fc_ph                (),
    .cfg_fc_pd                (),
    .cfg_fc_nph               (),
    .cfg_fc_npd               (),
    .cfg_fc_cplh              (),
    .cfg_fc_cpld              (),
    .cfg_fc_sel               (3'b100),

    .cfg_mgmt_addr            ('0),
    .cfg_mgmt_function_number ('0),
    .cfg_mgmt_write           (1'b0),
    .cfg_mgmt_write_data      ('0),
    .cfg_mgmt_byte_enable     ('0),
    .cfg_mgmt_read            (1'b0),
    .cfg_mgmt_read_data       (),
    .cfg_mgmt_read_write_done (),
    .cfg_mgmt_debug_access    (1'b0),

    .cfg_interrupt_msi_int('0),
    .cfg_interrupt_msi_enable(),
    .cfg_interrupt_msi_sent(),
    .cfg_interrupt_msi_fail(),
    .cfg_interrupt_msix_address('0),
    .cfg_interrupt_msix_data('0),
    .cfg_interrupt_msix_int(1'b0),
    .cfg_interrupt_msix_enable(),
    .cfg_interrupt_msix_sent(),
    .cfg_interrupt_msix_fail(),
    .cfg_err_cor_in(1'b0),
    .cfg_err_uncor_in(1'b0),
    .cfg_err_cor_out(),
    .cfg_err_nonfatal_out(),
    .cfg_err_fatal_out(),

    .pipe_txdata         (mac_txdata),
    .pipe_txdatak        (mac_txdatak),
    .pipe_txdata_valid   (phy_txdata_valid),
    .pipe_txstart_block  (phy_txstart_block),
    .pipe_txsync_header  (phy_txsync_header),
    .pipe_rxdata         (mac_rxdata),
    .pipe_rxdatak        (mac_rxdatak),
    .pipe_rxdata_valid   (phy_rxdata_valid),
    .pipe_rxstart_block  (phy_rxstart_block),
    .pipe_rxsync_header  (phy_rxsync_header),
    .pipe_txdetectrx     (phy_txdetectrx),
    .pipe_txelecidle     (phy_txelecidle),
    .pipe_txcompliance   (phy_txcompliance),
    .pipe_rxpolarity     (phy_rxpolarity),
    .pipe_powerdown      (phy_powerdown),
    .pipe_rate           (phy_rate_mac),
    .pipe_rxvalid        (phy_rxvalid),
    .pipe_phystatus      (phy_phystatus),
    .pipe_phystatus_rst  (pipe_phystatus_rst_bus),
    .pipe_rxelecidle     (phy_rxelecidle),
    .pipe_rxstatus       (phy_rxstatus),
    .pipe_txmargin       (phy_txmargin),
    .pipe_txswing        (phy_txswing),
    .pipe_txdeemph       (phy_txdeemph),
    .pipe_txeq_ctrl      (phy_txeq_ctrl),
    .pipe_txeq_preset    (phy_txeq_preset),
    .pipe_txeq_coeff     (phy_txeq_coeff),
    .pipe_txeq_fs        (phy_txeq_fs),
    .pipe_txeq_lf        (phy_txeq_lf),
    .pipe_txeq_new_coeff (phy_txeq_new_coeff),
    .pipe_txeq_done      (phy_txeq_done),
    .pipe_rxeq_ctrl        (phy_rxeq_ctrl),
    .pipe_rxeq_txpreset    (phy_rxeq_txpreset),
    .pipe_rxeq_preset_sel  (phy_rxeq_preset_sel),
    .pipe_rxeq_new_txcoeff (phy_rxeq_new_txcoeff),
    .pipe_rxeq_adapt_done  (phy_rxeq_adapt_done),
    .pipe_rxeq_done        (phy_rxeq_done),
    .pipe_as_mac_in_detect (as_mac_in_detect),
    .pipe_as_cdr_hold_req  (as_cdr_hold_req),
    .pipe_as_mac_in_L0     (),
    .pipe_cfg_rx_pm_state  (),

    .cfg_ltssm_state (cfg_ltssm_state),
    .link_up         (link_up)
  );

endmodule

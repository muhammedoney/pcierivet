// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// VCU118 Endpoint shell: Rivet Gen2 controller + rivet_pcie_phy_wrap (PG239).
// Config completions stay inside the controller. BAR0 Mem32 uses rivet_tl_pio_app.
// Requester (RQ/RC) is idle until a later host-memory step.
//
// pcie_phy_0 is created by fpga/vcu118/create_project.tcl (not checked in).

module rivet_vcu118_ep #(
  parameter int unsigned GEN               = 2,
  parameter int unsigned PHY_RATE_W        = 2,
  parameter bit          SPEED_CHANGE_EN   = 1'b1,
  parameter int unsigned LTSSM_TIMER_SCALE = 1,
  parameter int unsigned N_TS1_POLLING     = 1024,
  // BAR0 debug page identification (create_project.tcl sets both).
  parameter logic [31:0] BUILD_ID          = 32'h0,
  parameter logic [31:0] BUILD_DATE        = 32'h0,
  // Link ILA (ila_link, created by create_project.tcl). The BFM top sets 0.
  parameter bit          ILA_EN            = 1'b1
) (
  input  logic        sys_clk_p,
  input  logic        sys_clk_n,
  input  logic        pcie_perst_n,
  input  logic        cpu_reset,

  output logic [3:0]  pci_exp_txp,
  output logic [3:0]  pci_exp_txn,
  input  logic [3:0]  pci_exp_rxp,
  input  logic [3:0]  pci_exp_rxn,

  output logic [7:0]  led
);

  localparam int unsigned LANES           = 4;
  localparam int unsigned PIPE_DATA_WIDTH = (GEN == 4) ? 64 : 16;
  localparam int unsigned AXI_DATA_WIDTH  = (GEN == 4) ? 256 : 64;
  localparam int unsigned AXI_KEEP_WIDTH  = AXI_DATA_WIDTH / 32;

  logic sys_rst_n;
  logic sys_clk;
  logic sys_clk_gt;
  logic sys_clk_bufg;
  logic pipe_clk;
  logic user_clk;
  logic phy_ready;
  logic link_up;
  logic [5:0] cfg_ltssm_state;
  logic [LANES-1:0] gt_gtpowergood;
  logic [23:0] hb_q;
  logic [4:0]  dl_event;
  logic        dbg_rd_req, dbg_rd_valid, dbg_clr;
  logic [5:0]  dbg_rd_addr;
  logic [31:0] dbg_rd_data;
  logic [31:0] dbg_cnt_recovery;

  logic [LANES-1:0]                phy_txdata_valid;
  logic [LANES-1:0]                phy_txstart_block;
  logic [2*LANES-1:0]              phy_txsync_header;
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

  logic [PIPE_DATA_WIDTH*LANES-1:0] mac_txdata;
  logic [2*LANES-1:0]               mac_txdatak;
  logic [PIPE_DATA_WIDTH*LANES-1:0] mac_rxdata;
  logic [2*LANES-1:0]               mac_rxdatak;
  logic [LANES-1:0]                 pipe_phystatus_rst_bus;

  logic [AXI_DATA_WIDTH-1:0] cq_tdata, cc_tdata;
  logic [AXI_KEEP_WIDTH-1:0] cq_tkeep, cc_tkeep;
  logic        cq_tlast, cq_tvalid, cq_tready;
  logic        cc_tlast, cc_tvalid;
  logic [3:0]  cc_tready;
  logic [87:0] cq_tuser;
  logic [32:0] cc_tuser;

  // Slot PERST is active-low. CPU_RESET (SW9) is active-high.
  assign sys_rst_n = pcie_perst_n & ~cpu_reset;

  IBUFDS_GTE4 u_refclk (
    .O     (sys_clk_gt),
    .ODIV2 (sys_clk),
    .I     (sys_clk_p),
    .CEB   (1'b0),
    .IB    (sys_clk_n)
  );

  BUFG_GT u_bufg_ref (
    .CE      (gt_gtpowergood[0]),
    .CEMASK  (1'b0),
    .CLR     (1'b0),
    .CLRMASK (1'b0),
    .DIV     (3'd0),
    .I       (sys_clk),
    .O       (sys_clk_bufg)
  );

  rivet_pcie_phy_wrap #(
    .BOARD           (rivet_pkg::RIVET_BOARD_VCU118),
    .LANES           (LANES),
    .PIPE_DATA_WIDTH (PIPE_DATA_WIDTH),
    .PHY_RATE_W      (PHY_RATE_W)
  ) u_phy (
    .phy_refclk         (sys_clk_bufg),
    .phy_gtrefclk       (sys_clk_gt),
    .phy_rst_n          (sys_rst_n),
    .pclk               (pipe_clk),
    .user_clk           (user_clk),
    .phy_ready          (phy_ready),
    .gt_gtpowergood     (gt_gtpowergood),
    .pci_exp_txp        (pci_exp_txp),
    .pci_exp_txn        (pci_exp_txn),
    .pci_exp_rxp        (pci_exp_rxp),
    .pci_exp_rxn        (pci_exp_rxn),
    .pipe_txdata        (mac_txdata),
    .pipe_txdatak       (mac_txdatak),
    .pipe_txdata_valid  (phy_txdata_valid),
    .pipe_txstart_block (phy_txstart_block),
    .pipe_txsync_header (phy_txsync_header),
    .pipe_rxdata        (mac_rxdata),
    .pipe_rxdatak       (mac_rxdatak),
    .pipe_rxdata_valid  (phy_rxdata_valid),
    .pipe_rxstart_block (phy_rxstart_block),
    .pipe_rxsync_header (phy_rxsync_header),
    .pipe_txdetectrx    (phy_txdetectrx),
    .pipe_txelecidle    (phy_txelecidle),
    .pipe_txcompliance  (phy_txcompliance),
    .pipe_rxpolarity    (phy_rxpolarity),
    .pipe_powerdown     (phy_powerdown),
    .pipe_rate          (phy_rate_mac),
    .pipe_rxvalid       (phy_rxvalid),
    .pipe_phystatus     (phy_phystatus),
    .pipe_phystatus_rst (pipe_phystatus_rst_bus),
    .pipe_rxelecidle    (phy_rxelecidle),
    .pipe_rxstatus      (phy_rxstatus),
    .pipe_txmargin      (phy_txmargin),
    .pipe_txswing       (phy_txswing),
    .pipe_txdeemph      (phy_txdeemph),
    .pipe_txeq_ctrl     (phy_txeq_ctrl),
    .pipe_txeq_preset   (phy_txeq_preset),
    .pipe_txeq_coeff    (phy_txeq_coeff),
    .pipe_txeq_fs       (phy_txeq_fs),
    .pipe_txeq_lf       (phy_txeq_lf),
    .pipe_txeq_new_coeff (phy_txeq_new_coeff),
    .pipe_txeq_done     (phy_txeq_done),
    .pipe_rxeq_ctrl     (phy_rxeq_ctrl),
    .pipe_rxeq_txpreset (phy_rxeq_txpreset),
    .pipe_rxeq_preset_sel (phy_rxeq_preset_sel),
    .pipe_rxeq_new_txcoeff (phy_rxeq_new_txcoeff),
    .pipe_rxeq_adapt_done (phy_rxeq_adapt_done),
    .pipe_rxeq_done     (phy_rxeq_done),
    .pipe_as_mac_in_detect (as_mac_in_detect),
    .pipe_as_cdr_hold_req  (as_cdr_hold_req),
    .pcie_ltssm_state      (cfg_ltssm_state),
    .pcie_link_reach_target (link_up)
  );

  // PERST# and CPU_RESET reach these flops through one LUT. Each clock gets a
  // plain reset synchronizer (asserts at once, releases on the second edge),
  // and only its output drives asynchronous resets in that clock.
  (* ASYNC_REG = "TRUE" *) logic [1:0] prst_sync_q;   // pipe_clk
  (* ASYNC_REG = "TRUE" *) logic [1:0] urst_sync_q;   // user_clk
  always_ff @(posedge pipe_clk or negedge sys_rst_n) begin
    if (!sys_rst_n) prst_sync_q <= 2'b00;
    else            prst_sync_q <= {prst_sync_q[0], 1'b1};
  end
  always_ff @(posedge user_clk or negedge sys_rst_n) begin
    if (!sys_rst_n) urst_sync_q <= 2'b00;
    else            urst_sync_q <= {urst_sync_q[0], 1'b1};
  end

  // The PIO app leaves reset once the PHY is ready, in user_clk.
  (* ASYNC_REG = "TRUE" *) logic [3:0] pio_rst_sync_q;
  logic pio_rst_n;
  always_ff @(posedge user_clk or negedge urst_sync_q[1]) begin
    if (!urst_sync_q[1])
      pio_rst_sync_q <= 4'b0000;
    else if (!phy_ready)
      pio_rst_sync_q <= 4'b0000;
    else
      pio_rst_sync_q <= {pio_rst_sync_q[2:0], 1'b1};
  end
  assign pio_rst_n = pio_rst_sync_q[3];

  generate
    if (GEN == 4) begin : g_pio256
      // The 256-bit PIO has no debug page.
      assign dbg_rd_req  = 1'b0;
      assign dbg_rd_addr = '0;
      assign dbg_clr     = 1'b0;
      rivet_fpga_pio256 u_pio (
        .clk_i            (user_clk),
        .rst_ni           (pio_rst_n),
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
        .s_axis_cc_tuser  (cc_tuser)
      );
    end else begin : g_pio64
      rivet_tl_pio_app #(.DBG_EN(1'b1)) u_pio (
        .clk_i            (user_clk),
        .rst_ni           (pio_rst_n),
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
        .dbg_rd_req_o     (dbg_rd_req),
        .dbg_rd_addr_o    (dbg_rd_addr),
        .dbg_rd_data_i    (dbg_rd_data),
        .dbg_rd_valid_i   (dbg_rd_valid),
        .dbg_clr_o        (dbg_clr)
      );
    end
  endgenerate

  // BAR0 0x8000-0x80FF debug page (64-bit PIO only). Its reset is the board
  // CPU_RESET button alone, so the counters and LTSSM history survive
  // PERST# and host reboots.
  (* ASYNC_REG = "TRUE" *) logic [3:0] dbg_prst_q, dbg_urst_q;
  always_ff @(posedge pipe_clk or posedge cpu_reset) begin
    if (cpu_reset) dbg_prst_q <= 4'b0000;
    else           dbg_prst_q <= {dbg_prst_q[2:0], 1'b1};
  end
  always_ff @(posedge user_clk or posedge cpu_reset) begin
    if (cpu_reset) dbg_urst_q <= 4'b0000;
    else           dbg_urst_q <= {dbg_urst_q[2:0], 1'b1};
  end

  rivet_dbg_regs #(.BUILD_ID(BUILD_ID), .BUILD_DATE(BUILD_DATE)) u_dbg (
    .pclk_i     (pipe_clk),
    .prst_ni    (dbg_prst_q[3]),
    .ltssm_i    (cfg_ltssm_state),
    .link_up_i  (link_up),
    .rate_i     (3'(phy_rate_mac)),
    .rxstatus_i (phy_rxstatus),
    .rxvalid_i  (phy_rxvalid),
    .dl_event_i (dl_event),
    .uclk_i     (user_clk),
    .urst_ni    (dbg_urst_q[3]),
    .rd_addr_i  (dbg_rd_addr),
    .rd_req_i   (dbg_rd_req),
    .rd_data_o  (dbg_rd_data),
    .rd_valid_o (dbg_rd_valid),
    .clr_i      (dbg_clr),
    .cnt_recovery_o (dbg_cnt_recovery)
  );

  // The controller's PIPE-side reset: released once the PHY reports ready
  // (PG239 holds phy_ready low until its clocks and GT reset are done).
  logic ctrl_preset_n;
  assign ctrl_preset_n = phy_ready;

  rivet_pcie_ctrl #(
    .MODE              (0),
    .GEN               (GEN),
    .SPEED_CHANGE_EN   (SPEED_CHANGE_EN),
    .LANES             (LANES),
    .PIPE_DATA_WIDTH   (PIPE_DATA_WIDTH),
    .AXI_DATA_WIDTH    (AXI_DATA_WIDTH),
    .LTSSM_TIMER_SCALE (LTSSM_TIMER_SCALE),
    .N_TS1_POLLING     (N_TS1_POLLING)
  ) u_ctrl (
    .user_clk    (user_clk),
    .user_resetn (sys_rst_n),
    .pclk        (pipe_clk),
    .preset_n    (ctrl_preset_n),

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
    .s_axis_rq_tdata  ('0),
    .s_axis_rq_tkeep  ('0),
    .s_axis_rq_tlast  (1'b0),
    .s_axis_rq_tvalid (1'b0),
    .s_axis_rq_tready (),
    .s_axis_rq_tuser  ('0),
    .m_axis_rc_tdata  (),
    .m_axis_rc_tkeep  (),
    .m_axis_rc_tlast  (),
    .m_axis_rc_tvalid (),
    .m_axis_rc_tready (1'b1),
    .m_axis_rc_tuser  (),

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

    .cfg_interrupt_msi_int    ('0),
    .cfg_interrupt_msi_enable (),
    .cfg_interrupt_msi_sent   (),
    .cfg_interrupt_msi_fail   (),
    .cfg_interrupt_msix_address ('0),
    .cfg_interrupt_msix_data  ('0),
    .cfg_interrupt_msix_int   (1'b0),
    .cfg_interrupt_msix_enable (),
    .cfg_interrupt_msix_sent  (),
    .cfg_interrupt_msix_fail  (),
    .cfg_err_cor_in           (1'b0),
    .cfg_err_uncor_in         (1'b0),
    .cfg_err_cor_out          (),
    .cfg_err_nonfatal_out     (),
    .cfg_err_fatal_out        (),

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
    .link_up         (link_up),
    .dbg_dl_event_o  (dl_event)
  );

  always_ff @(posedge pipe_clk or negedge prst_sync_q[1]) begin
    if (!prst_sync_q[1]) hb_q <= '0;
    else            hb_q <= hb_q + 24'd1;
  end

  // Link ILA on pipe_clk. The probe nets are kept by name so the trigger
  // scripts in fpga/vcu118/debug find them in the .ltx file. The dwell
  // counters and CNT_RECOVERY use the debug page reset (CPU_RESET only).
  //   probe0  LTSSM state      probe6  PhyStatus per lane
  //   probe1  link up          probe7  dbg_dl_event_o
  //   probe2  PIPE rate        probe8  cycles in Polling (6'h02-6'h04)
  //   probe3  RxStatus         probe9  cycles in Configuration (6'h05-6'h0A)
  //   probe4  RxValid          probe10 CNT_RECOVERY bit 4
  //   probe5  RxElecIdle
  (* dont_touch = "true" *) logic [5:0]  ila_ltssm;
  (* dont_touch = "true" *) logic        ila_link_up;
  (* dont_touch = "true" *) logic [2:0]  ila_rate;
  (* dont_touch = "true" *) logic [11:0] ila_rxstatus;
  (* dont_touch = "true" *) logic [3:0]  ila_rxvalid;
  (* dont_touch = "true" *) logic [3:0]  ila_rxelecidle;
  (* dont_touch = "true" *) logic [3:0]  ila_phystatus;
  (* dont_touch = "true" *) logic [4:0]  ila_dl_event;
  (* dont_touch = "true" *) logic [23:0] ila_poll_dwell;
  (* dont_touch = "true" *) logic [23:0] ila_cfg_dwell;
  (* dont_touch = "true" *) logic        ila_recov_cnt4;

  generate
    if (ILA_EN) begin : g_ila
      assign ila_ltssm      = cfg_ltssm_state;
      assign ila_link_up    = link_up;
      assign ila_rate       = 3'(phy_rate_mac);
      assign ila_rxstatus   = phy_rxstatus;
      assign ila_rxvalid    = phy_rxvalid;
      assign ila_rxelecidle = phy_rxelecidle;
      assign ila_phystatus  = phy_phystatus;
      assign ila_dl_event   = dl_event;
      assign ila_recov_cnt4 = dbg_cnt_recovery[4];

      // The dwell counters sit next to the ILA, far from the debug page. Two
      // plain registers carry the debug reset there; its net is all routing.
      (* SHREG_EXTRACT = "NO" *) logic [1:0] ila_rst_q;
      always_ff @(posedge pipe_clk) ila_rst_q <= {ila_rst_q[0], dbg_prst_q[3]};

      rivet_ltssm_dwell #(.LO(6'h02), .HI(6'h04), .W(24)) u_poll_dwell (
        .clk_i (pipe_clk), .rst_ni (ila_rst_q[1]), .ltssm_i (cfg_ltssm_state),
        .cnt_o (ila_poll_dwell)
      );
      rivet_ltssm_dwell #(.LO(6'h05), .HI(6'h0A), .W(24)) u_cfg_dwell (
        .clk_i (pipe_clk), .rst_ni (ila_rst_q[1]), .ltssm_i (cfg_ltssm_state),
        .cnt_o (ila_cfg_dwell)
      );

      ila_link u_ila (
        .clk     (pipe_clk),
        .probe0  (ila_ltssm),
        .probe1  (ila_link_up),
        .probe2  (ila_rate),
        .probe3  (ila_rxstatus),
        .probe4  (ila_rxvalid),
        .probe5  (ila_rxelecidle),
        .probe6  (ila_phystatus),
        .probe7  (ila_dl_event),
        .probe8  (ila_poll_dwell),
        .probe9  (ila_cfg_dwell),
        .probe10 (ila_recov_cnt4)
      );
    end else begin : g_no_ila
      assign ila_ltssm      = '0;
      assign ila_link_up    = 1'b0;
      assign ila_rate       = '0;
      assign ila_rxstatus   = '0;
      assign ila_rxvalid    = '0;
      assign ila_rxelecidle = '0;
      assign ila_phystatus  = '0;
      assign ila_dl_event   = '0;
      assign ila_poll_dwell = '0;
      assign ila_cfg_dwell  = '0;
      assign ila_recov_cnt4 = 1'b0;
    end
  endgenerate

`ifndef SYNTHESIS
  // Reset order. The controller's preset_n rises only while the PHY reports
  // ready. The controller leaves reset in pipe_clk (its synchronized reset,
  // u_ctrl.pclk_rst_sync_n) no sooner than 2 pipe_clk cycles after PERST#
  // rises: preset_n itself may rise with PERST#, because the PHY can report
  // ready as soon as its reset input is released, and the controller
  // synchronizes it. Failures print "Rivet FAIL", which the board runs
  // (scripts/regr/run_gate.ps1 -Rtl) treat as a failure.
  int unsigned perst_hi_cycles = 0;
  logic        preset_q        = 1'b0;
  logic        ctrl_rst_q      = 1'b0;
  always @(posedge pipe_clk) begin
    perst_hi_cycles <= !pcie_perst_n ? 0 : (perst_hi_cycles < 255) ? perst_hi_cycles + 1 : 255;
    preset_q        <= ctrl_preset_n;
    ctrl_rst_q      <= u_ctrl.pclk_rst_sync_n;
    if ((ctrl_preset_n === 1'b1) && (preset_q === 1'b0) && (phy_ready !== 1'b1)) begin
      $display("[%t] : Rivet FAIL --- reset order: preset_n rose before phy_ready", $realtime);
      $error("preset_n rose before phy_ready");
    end
    if ((u_ctrl.pclk_rst_sync_n === 1'b1) && (ctrl_rst_q !== 1'b1)) begin
      if ((pcie_perst_n !== 1'b1) || (phy_ready !== 1'b1) || (perst_hi_cycles < 2)) begin
        $display("[%t] : Rivet FAIL --- reset order: controller left reset %0d pipe_clk cycles after PERST# (needs 2, PHY ready)",
                 $realtime, perst_hi_cycles);
        $error("controller left reset too early");
      end else
        $display("[%t] : reset order OK: controller left reset %0d pipe_clk cycles after PERST#",
                 $realtime, perst_hi_cycles);
    end
  end

  // Clock-free half of the same rule: whenever PERST# is low the controller
  // is in reset (pipe_clk may be stopped then, so no cycle count applies).
  always @(pcie_perst_n or u_ctrl.pclk_rst_sync_n) begin
    #1;
    if ((pcie_perst_n === 1'b0) && (u_ctrl.pclk_rst_sync_n !== 1'b0)) begin
      $display("[%t] : Rivet FAIL --- reset order: controller out of reset while PERST# is low", $realtime);
      $error("controller out of reset while PERST# is low");
    end
  end
`endif

  // GPIO LEDs, DS37..DS30. L0 is 6'h10, so led[4] is the L0 bit of LTSSM.
  assign led[0]   = link_up;
  assign led[1]   = phy_ready;
  assign led[2]   = hb_q[23];
  assign led[7:3] = cfg_ltssm_state[4:0];

endmodule

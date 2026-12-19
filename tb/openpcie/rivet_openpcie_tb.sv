// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Rivet's Gen2 x4 Endpoint against openPCIE_BFM's Artix-7 root-complex
// model, an outside PCIe model with its own checker of PCIe 2.1 rules. The
// BFM is GPL/BSD and is not part of this repository:
// scripts/bfm_openpcie/fetch.sh clones it into build/openpcie_bfm and
// scripts/sim_openpcie_bfm.sh builds this bench with the BFM's own Makefile,
// which names the top `tb` and passes the parameters below.
//
//   u_rc   PIPExN__pcieVHost, EndPoint 0 (BFM 3.sw/a7rc, VProc node 2)
//     |    symbols
//   u_phy  pipe_phy_core: the PHY side of PIPE, with its handshakes
//     |    PIPE, 16 bits per lane; PCLK 125 MHz at Gen1, 250 MHz at Gen2
//   u_ctrl rivet_pcie_ctrl (MODE=EP, GEN=2, LANES=4, real LTSSM timers)
//   u_pio  rivet_tl_pio_app behind BAR0, RAM as large as BAR0 (64 KiB)
//
// The run passes when the RC model prints RC MODEL RESULT: PASS (link up,
// every request completed, no rule violation). It sets the rate: PCLK
// follows its Gen2ClkSel, as in the BFM's own bench.

module tb #(
    parameter int LANES     = 4,     // the BFM Makefile's; this bench is x4
    parameter int RUN_US    = 2000,
    parameter bit PHY       = 1,     // unused: the PHY is always there
    parameter bit X1        = 0,     // unused
    parameter bit WAVES     = 0,
    parameter bit WAVES_X4  = 0,     // unused
    parameter bit WAVES_VCD = 0
);

  import openPCIE_BFM_pkg::*;

  localparam int L = 4;
  localparam int N = 2 * L;          // symbols per PCLK, two per lane

  bit   pclk, uclk;
  bit   nreset;      // the RC model's reset
  bit   ep_nreset;   // PERST# to the endpoint, a little later
  bit   rate_sel;
  logic rc_gen2;
  logic rc_perst_n;  // PERST# the RC model drives during the run
  logic ep_rst_n;

  assign ep_rst_n = ep_nreset & rc_perst_n;

  initial begin
    pclk = 1'b0; uclk = 1'b0;
    nreset = 1'b0; rate_sel = 1'b0;
    // Registers start at random values (the BFM's INIT_SEED). A falling edge
    // on PERST# lets the asynchronous reset synchronizers clear, as power-on
    // does; a reset already low at time 0 gives them no edge.
    ep_nreset = 1'b1;
    #1ps ep_nreset = 1'b0;
  end

  always @(rc_gen2) rate_sel = (rc_gen2 === 1'b1);
  // PCLK 125 MHz at Gen1, 250 MHz at Gen2; the user clock a little slower
  // than 250 MHz and unrelated, so the clock crossings are exercised
  always #(rate_sel ? 2ns : 4ns) pclk = ~pclk;
  always #2.05ns uclk = ~uclk;

  initial begin
    #(1us) nreset <= 1'b1;
    #(487ns) ep_nreset <= 1'b1;
    #(RUN_US * 1us - 1us - 487ns);
    $fatal(1, "time limit of %0d us: no RC MODEL RESULT", RUN_US);
  end

  if (WAVES) begin : g_dump
    initial begin
      $dumpfile(WAVES_VCD ? "tb.vcd" : "tb.fst");
      $dumpvars(1, u_rc);
      $dumpvars(1, u_ctrl);
    end
  end

  // -------------------------------------------------------------------------
  // The root-complex model and the PHY between it and Rivet
  // -------------------------------------------------------------------------
  vh_rx_sym_t [N-1:0] rc_rx;
  vh_sym_t    [N-1:0] rc_tx;

  logic [16*L-1:0] p_tx_data, p_rx_data;
  logic [ 2*L-1:0] p_tx_datak, p_rx_datak;
  logic [   L-1:0] p_tx_elec_idle, p_rx_valid, p_rx_elec_idle;
  logic [     1:0] p_powerdown;
  logic [     2:0] p_rate;
  logic [     2:0] p_rx_status;
  logic            p_tx_detect_rx, p_phy_status, p_phy_rdy;

  PIPExN__pcieVHost #(
      .NodeNum   (2),
      .EndPoint  (0),
      .Lanes     (L),
      .DataWidth (16)
  ) u_rc (
      .pclk               (pclk),
      .gen2               (rate_sel),
      .nreset             (nreset),
      .Gen2ClkSel         (rc_gen2),
      .PerstN             (rc_perst_n),
      .Rx                 (rc_rx),
      .Tx                 (rc_tx),
      .pipe_dn_pclk       (),
      .pipe_dn_data       (),
      .pipe_dn_datak      (),
      .pipe_up_pclk       (),
      .pipe_up_data       (),
      .pipe_up_datak      (),
      .dll_clk            (pclk),
      .dll_rx_data        (),
      .dll_rx_tlp_valid   (),
      .dll_rx_tlp_first   (),
      .dll_rx_tlp_last    (),
      .dll_rx_hdr_credit  (),
      .dll_rx_data_credit (),
      .dll_rx_update_type (),
      .dll_rx_packet_type (),
      .dll_rx_dllp_valid  (),
      .dllp_clk           (),
      .dllp_dn_data       (),
      .dllp_dn_valid      (),
      .dllp_up_data       (),
      .dllp_up_valid      (),
      .tx_clk             (),
      .tx_tlp_data        (),
      .tx_tlp_sop         (),
      .tx_tlp_eop         (),
      .tx_tlp_valid       (),
      .tx_peer_data       (),
      .tx_peer_sop        (),
      .tx_peer_eop        (),
      .tx_peer_valid      (),
      .rx_clk             (),
      .rx_tlp_data        (),
      .rx_tlp_sop         (),
      .rx_tlp_eop         (),
      .rx_tlp_valid       (),
      .rx_peer_data       (),
      .rx_peer_sop        (),
      .rx_peer_eop        (),
      .rx_peer_valid      ()
  );

  // The RC model's TX through one register stage, as in the BFM's bench.
  vh_sym_t [N-1:0] rc_tx_q;
  always_ff @(posedge pclk or negedge nreset) begin
    if (!nreset) rc_tx_q <= {N{NOSIG_SYM}};
    else         rc_tx_q <= rc_tx;
  end

  pipe_phy_core #(
      .LANES   (L),
      .BYTES   (2),
      .TX_FLOP (1)
  ) u_phy (
      .pclk         (pclk),
      .rst_n        (ep_rst_n),
      .phy_rdy      (p_phy_rdy),
      .mac_reset    (!ep_rst_n),
      .powerdown    (p_powerdown),
      .rate         (p_rate[0]),
      .tx_detect_rx (p_tx_detect_rx),
      .tx_elec_idle (p_tx_elec_idle),
      .tx_data      (p_tx_data),
      .tx_datak     (p_tx_datak),
      .phy_status   (p_phy_status),
      .rx_status    (p_rx_status),
      .rx_valid     (p_rx_valid),
      .rx_elec_idle (p_rx_elec_idle),
      .rx_data      (p_rx_data),
      .rx_datak     (p_rx_datak),
      .rcvr_present (nreset),
      .host_rx      (rc_rx),
      .host_tx      (rc_tx_q)
  );

  // -------------------------------------------------------------------------
  // Rivet Endpoint
  // -------------------------------------------------------------------------
  logic        rst_n;
  assign rst_n = ep_rst_n;

  logic [63:0] cq_tdata, cc_tdata;
  logic [1:0]  cq_tkeep, cc_tkeep;
  logic        cq_tlast, cq_tvalid, cq_tready, cc_tlast, cc_tvalid;
  logic [3:0]  cc_tready, rq_tready;
  logic [87:0] cq_tuser;
  logic [32:0] cc_tuser;
  logic [5:0]  ltssm;
  logic        link_up;

  rivet_tl_pio_app #(.PIO_N(16384)) u_pio (
      .clk_i            (uclk),
      .rst_ni           (rst_n),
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
      .dbg_rd_req_o     (),
      .dbg_rd_addr_o    (),
      .dbg_rd_data_i    (32'h0),
      .dbg_rd_valid_i   (1'b0),
      .dbg_clr_o        ()
  );

  rivet_pcie_ctrl #(
      .MODE              (0),
      .GEN               (2),
      .SPEED_CHANGE_EN   (1'b1),
      .LANES             (L),
      .PIPE_DATA_WIDTH   (16),
      .LTSSM_TIMER_SCALE (1),
      .N_TS1_POLLING     (1024)
  ) u_ctrl (
      .user_clk    (uclk),
      .user_resetn (rst_n),
      .pclk        (pclk),
      .preset_n    (rst_n),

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
      .s_axis_rq_tready (rq_tready),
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
      .cfg_fc_ph            (),
      .cfg_fc_pd            (),
      .cfg_fc_nph           (),
      .cfg_fc_npd           (),
      .cfg_fc_cplh          (),
      .cfg_fc_cpld          (),
      .cfg_fc_sel           (3'b100),

      .cfg_mgmt_addr            ('0),
      .cfg_mgmt_function_number ('0),
      .cfg_mgmt_write           (1'b0),
      .cfg_mgmt_write_data      ('0),
      .cfg_mgmt_byte_enable     ('0),
      .cfg_mgmt_read            (1'b0),
      .cfg_mgmt_read_data       (),
      .cfg_mgmt_read_write_done (),
      .cfg_mgmt_debug_access    (1'b0),

      .cfg_interrupt_msi_int      ('0),
      .cfg_interrupt_msi_enable   (),
      .cfg_interrupt_msi_sent     (),
      .cfg_interrupt_msi_fail     (),
      .cfg_interrupt_msix_address ('0),
      .cfg_interrupt_msix_data    ('0),
      .cfg_interrupt_msix_int     (1'b0),
      .cfg_interrupt_msix_enable  (),
      .cfg_interrupt_msix_sent    (),
      .cfg_interrupt_msix_fail    (),
      .cfg_err_cor_in             (1'b0),
      .cfg_err_uncor_in           (1'b0),
      .cfg_err_cor_out            (),
      .cfg_err_nonfatal_out       (),
      .cfg_err_fatal_out          (),

      .pipe_txdata           (p_tx_data),
      .pipe_txdatak          (p_tx_datak),
      .pipe_txdata_valid     (),
      .pipe_txstart_block    (),
      .pipe_txsync_header    (),
      .pipe_rxdata           (p_rx_data),
      .pipe_rxdatak          (p_rx_datak),
      .pipe_rxdata_valid     ({L{1'b1}}),
      .pipe_rxstart_block    ('0),
      .pipe_rxsync_header    ('0),
      .pipe_txdetectrx       (p_tx_detect_rx),
      .pipe_txelecidle       (p_tx_elec_idle),
      .pipe_txcompliance     (),
      .pipe_rxpolarity       (),
      .pipe_powerdown        (p_powerdown),
      .pipe_rate             (p_rate),
      .pipe_rxvalid          (p_rx_valid),
      .pipe_phystatus        ({L{p_phy_status}}),
      .pipe_phystatus_rst    ({L{!p_phy_rdy}}),
      .pipe_rxelecidle       (p_rx_elec_idle),
      .pipe_rxstatus         ({L{p_rx_status}}),
      .pipe_txmargin         (),
      .pipe_txswing          (),
      .pipe_txdeemph         (),
      .pipe_txeq_ctrl        (),
      .pipe_txeq_preset      (),
      .pipe_txeq_coeff       (),
      .pipe_txeq_fs          (6'd0),
      .pipe_txeq_lf          (6'd0),
      .pipe_txeq_new_coeff   ('0),
      .pipe_txeq_done        ('0),
      .pipe_rxeq_ctrl        (),
      .pipe_rxeq_txpreset    (),
      .pipe_rxeq_preset_sel  ('0),
      .pipe_rxeq_new_txcoeff ('0),
      .pipe_rxeq_adapt_done  ('0),
      .pipe_rxeq_done        ('0),
      .pipe_as_mac_in_detect (),
      .pipe_as_cdr_hold_req  (),
      .pipe_as_mac_in_L0     (),
      .pipe_cfg_rx_pm_state  (),
      .cfg_ltssm_state       (ltssm),
      .link_up               (link_up),
      .dbg_dl_event_o        ()
  );

  // LTSSM transitions in the log, to place a failure.
  logic [5:0] ltssm_q = 6'h3F;
  always @(posedge pclk) begin
    if (ltssm !== ltssm_q) begin
      $display("[%0t] Rivet LTSSM 0x%02h link_up=%0b rate=%0d", $time, ltssm, link_up, p_rate);
      ltssm_q <= ltssm;
    end
  end

endmodule : tb

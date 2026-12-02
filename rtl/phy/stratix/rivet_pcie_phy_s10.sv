// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Stratix 10 H-tile PIPE PHY for DK-DEV-1SGX-H-A (1SG280HU2F50E2VG).
// Gen2 x4, 16-bit PIPE. The vendor modules are generated locally by
// fpga/s10gx/ip/create_phy.tcl into fpga/s10gx/build/ip (not in git):
//   rivet_s10_phy_phy            L/H-Tile Native PHY, PCIe PIPE Gen2 x4
//   rivet_s10_phy_pll            H-tile fPLL, 100 MHz refclk, bonding clocks
//   rivet_s10_phy_reset_release  Reset Release IP (nINIT_DONE)
//
// pclk is tx_clkout of the PCS bonding master (channel 2): 125 MHz in
// Gen1 and 250 MHz in Gen2. This module is the board PHY. rivet_pcie
// keeps pclk as an input for the other families.

module rivet_pcie_phy_s10 #(
  parameter int unsigned LANES           = 4,
  parameter int unsigned PIPE_DATA_WIDTH = 16
) (
  input  logic refclk,
  input  logic perst_n,

  output logic [LANES-1:0] tx_serial,
  input  logic [LANES-1:0] rx_serial,

  output logic pclk,
  output logic phy_ready,
  output logic ninit_done,

  input  logic [PIPE_DATA_WIDTH*LANES-1:0] pipe_txdata,
  input  logic [2*LANES-1:0]               pipe_txdatak,
  input  logic                             pipe_txdetectrx,
  input  logic [LANES-1:0]                 pipe_txelecidle,
  input  logic [LANES-1:0]                 pipe_txcompliance,
  input  logic [LANES-1:0]                 pipe_rxpolarity,
  input  logic [1:0]                       pipe_powerdown,
  input  logic [2:0]                       pipe_rate,
  input  logic [2:0]                       pipe_txmargin,
  input  logic                             pipe_txswing,
  input  logic                             pipe_txdeemph,

  output logic [PIPE_DATA_WIDTH*LANES-1:0] pipe_rxdata,
  output logic [2*LANES-1:0]               pipe_rxdatak,
  output logic [LANES-1:0]                 pipe_rxvalid,
  output logic [LANES-1:0]                 pipe_phystatus,
  output logic [LANES-1:0]                 pipe_phystatus_rst,
  output logic [LANES-1:0]                 pipe_rxelecidle,
  output logic [3*LANES-1:0]               pipe_rxstatus
);

  if (LANES != 4 || PIPE_DATA_WIDTH != 16) begin : g_cfg
    initial $error("rivet_pcie_phy_s10 is generated for Gen2 x4, 16-bit PIPE");
  end

// Quartus Pro does not always predefine SYNTHESIS for SystemVerilog.
// create_project.tcl also sets VERILOG_MACRO SYNTHESIS.
`ifdef QUARTUS
  `define RIVET_S10_VENDOR_PHY
`elsif ALTERA
  `define RIVET_S10_VENDOR_PHY
`elsif SYNTHESIS
  `define RIVET_S10_VENDOR_PHY
`endif

`ifdef RIVET_S10_VENDOR_PHY

  // PCS bonding master is channel 2 (see the generated Native PHY).
  localparam int unsigned PCLK_CH = 2;

  wire        pll_locked;
  wire        pll_cal_busy;
  wire        pll_pcie_clk;
  wire        pll_serial_clk;
  wire [5:0]  pll_bonding;
  wire [1:0]  pipe_sw;
  wire [1:0]  pipe_sw_done;
  wire [3:0]  tx_clkout;
  wire [3:0]  tx_cal_busy;
  wire [3:0]  rx_cal_busy;
  wire [3:0]  tx_digitalreset_stat;
  wire [3:0]  rx_digitalreset_stat;
  wire [3:0]  tx_analogreset_stat;
  wire [3:0]  rx_analogreset_stat;
  wire        phy_areset;

  // Hold the PMA/PCS in reset through configuration, PERST, and fPLL
  // calibration. Channel cal_busy is not in this term: folding it back
  // in would re-assert reset after the sequencer releases the channel.
  assign phy_areset = ~perst_n | ~ninit_done | pll_cal_busy | ~pll_locked;

  assign phy_ready = ninit_done & perst_n & pll_locked & ~pll_cal_busy &
                     ~(|tx_cal_busy) & ~(|rx_cal_busy) &
                     ~(|tx_digitalreset_stat) & ~(|rx_digitalreset_stat);

  assign pclk = tx_clkout[PCLK_CH];
  assign pipe_phystatus_rst = {LANES{!phy_ready}};

  // Gen1 electrical-idle inference is 3'b000, Gen2 is 3'b001.
  wire [11:0] eidle_infer_sel =
      (pipe_rate[1:0] == 2'b00) ? {4{3'b000}} : {4{3'b001}};

  rivet_s10_phy_reset_release u_reset_release (
    .ninit_done (ninit_done)
  );

  rivet_s10_phy_pll u_pll (
    .pll_refclk0       (refclk),
    .tx_serial_clk     (pll_serial_clk),
    .pll_locked        (pll_locked),
    .pll_pcie_clk      (pll_pcie_clk),
    .pll_cal_busy      (pll_cal_busy),
    .tx_bonding_clocks (pll_bonding),
    .pcie_sw           (pipe_sw),
    .pcie_sw_done      (pipe_sw_done)
  );

  rivet_s10_phy_phy u_phy (
    .pipe_sw_done              (pipe_sw_done),
    .pipe_sw                   (pipe_sw),
    .tx_analogreset            ({4{phy_areset}}),
    .rx_analogreset            ({4{phy_areset}}),
    .tx_digitalreset           ({4{phy_areset}}),
    .rx_digitalreset           ({4{phy_areset}}),
    .tx_analogreset_stat       (tx_analogreset_stat),
    .rx_analogreset_stat       (rx_analogreset_stat),
    .tx_digitalreset_stat      (tx_digitalreset_stat),
    .rx_digitalreset_stat      (rx_digitalreset_stat),
    .tx_cal_busy               (tx_cal_busy),
    .rx_cal_busy               (rx_cal_busy),
    .tx_bonding_clocks         ({4{pll_bonding}}),
    .rx_cdr_refclk0            (refclk),
    .tx_serial_data            (tx_serial),
    .rx_serial_data            (rx_serial),
    .rx_is_lockedtoref         (),
    .rx_is_lockedtodata        (),
    .tx_coreclkin              ({4{tx_clkout[PCLK_CH]}}),
    .rx_coreclkin              ({4{tx_clkout[PCLK_CH]}}),
    .tx_clkout                 (tx_clkout),
    .tx_clkout2                (),
    .rx_clkout                 (),
    .tx_parallel_data          (pipe_txdata),
    .tx_datak                  (pipe_txdatak),
    .pipe_tx_compliance        (pipe_txcompliance),
    .pipe_tx_elecidle          (pipe_txelecidle),
    .pipe_tx_detectrx_loopback ({4{pipe_txdetectrx}}),
    .pipe_powerdown            ({4{pipe_powerdown}}),
    .pipe_tx_margin            ({4{pipe_txmargin}}),
    .pipe_tx_deemph            ({4{pipe_txdeemph}}),
    .pipe_tx_swing             ({4{pipe_txswing}}),
    .pipe_rate                 ({4{pipe_rate[1:0]}}),
    .pipe_rx_polarity          (pipe_rxpolarity),
    .unused_tx_parallel_data   ('0),
    .rx_parallel_data          (pipe_rxdata),
    .rx_datak                  (pipe_rxdatak),
    .rx_syncstatus             (),
    .pipe_phy_status           (pipe_phystatus),
    .pipe_rx_valid             (pipe_rxvalid),
    .pipe_rx_status            (pipe_rxstatus),
    .unused_rx_parallel_data   (),
    .pipe_hclk_in              (pll_pcie_clk),
    .pipe_hclk_out             (),
    .pipe_rx_eidleinfersel     (eidle_infer_sel),
    .pipe_rx_elecidle          (pipe_rxelecidle)
  );

  wire _unused_pll_serial = pll_serial_clk;
  wire _unused_reset_stat = (|tx_analogreset_stat) | (|rx_analogreset_stat) |
                            _unused_pll_serial;

`else

  assign tx_serial          = '0;
  assign pclk               = 1'b0;
  assign phy_ready          = 1'b0;
  assign ninit_done         = 1'b1;
  assign pipe_rxdata        = '0;
  assign pipe_rxdatak       = '0;
  assign pipe_rxvalid       = '0;
  assign pipe_phystatus     = '0;
  assign pipe_phystatus_rst = {LANES{1'b1}};
  assign pipe_rxelecidle    = {LANES{1'b1}};
  assign pipe_rxstatus      = '0;

  wire _unused_stub = refclk ^ perst_n ^ pipe_txdetectrx ^ pipe_txswing ^
                      pipe_txdeemph ^ (|pipe_txdata) ^ (|pipe_txdatak) ^
                      (|pipe_txelecidle) ^ (|pipe_txcompliance) ^
                      (|pipe_rxpolarity) ^ (|pipe_powerdown) ^ (|pipe_rate) ^
                      (|pipe_txmargin) ^ (|rx_serial);

`endif

`ifdef RIVET_S10_VENDOR_PHY
  `undef RIVET_S10_VENDOR_PHY
`endif

endmodule

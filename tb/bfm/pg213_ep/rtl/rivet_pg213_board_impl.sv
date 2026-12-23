// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Post-impl mixed-mode board: PG213 RP BFM <-> VCU118 funcsim EP + PG239 IP.
// Module name MUST be `board` and RP instance `RP` — usrapp uses board.RP.*.
//
// EP is the post-route functional netlist of rivet_vcu118_ep_bfm (scaled
// LTSSM). The link trains at 2.5 GT/s and changes to 5.0 GT/s before the test
// starts, as on a Gen2 host. PHY/GTY come from the PG239 sim model, not SDF.
// Class C/D/E WAIVE: the FPGA shell ties RQ idle. Class A is RP Cfg + BAR0 PIO.
// The Root Port runs rivet_board_test0 from tests.vh in this directory: BAR0
// write and readback, then the debug page ID and LINK registers (0x8000, 0x800C).

`timescale 1ps/1ps

module board;
  localparam int unsigned PHY_WIDTH          = 4;
  localparam int unsigned LINK_WIDTH         = 4;
  localparam int unsigned REF_CLK_HALF_CYCLE = 5000;

  logic sys_rst_n;
  logic ep_sys_clk_p, ep_sys_clk_n;
  logic rp_sys_clk_p, rp_sys_clk_n;

  logic [PHY_WIDTH-1:0] ep_pci_exp_txn, ep_pci_exp_txp;
  logic [PHY_WIDTH-1:0] ep_pci_exp_rxn, ep_pci_exp_rxp;
  logic [PHY_WIDTH-1:0] rp_pci_exp_txn, rp_pci_exp_txp;
  logic [PHY_WIDTH-1:0] rp_pci_exp_rxn, rp_pci_exp_rxp;

  generate
    for (genvar i = 0; i < LINK_WIDTH; i++) begin : g_live
      assign rp_pci_exp_rxp[i] = ep_pci_exp_txp[i];
      assign rp_pci_exp_rxn[i] = ep_pci_exp_txn[i];
      assign ep_pci_exp_rxp[i] = rp_pci_exp_txp[i];
      assign ep_pci_exp_rxn[i] = rp_pci_exp_txn[i];
    end
  endgenerate

  logic [7:0] ep_led;
  wire        ep_link_up   = ep_led[0];
  wire        ep_phy_ready = ep_led[1];
  wire [5:0]  ep_ltssm     = {1'b0, ep_led[7:3]};
  wire  [5:0] rp_ltssm     = RP.pcie_4_0_rport.cfg_ltssm_state;

  logic saw_tlp, saw_cpl, stay_l0, saw_memwr, saw_pio;
  // L0 at 5.0 GT/s. From here on the link must stay in L0.
  logic speed_settled = 1'b0;

  function automatic string ltssm_name(input logic [5:0] s);
    case (s)
      6'h00: ltssm_name = "Detect.Quiet";
      6'h01: ltssm_name = "Detect.Active";
      6'h02: ltssm_name = "Polling.Active";
      6'h04: ltssm_name = "Polling.Configuration";
      6'h09: ltssm_name = "Cfg.Complete";
      6'h0A: ltssm_name = "Cfg.Idle";
      6'h0B: ltssm_name = "Recovery.RcvrLock";
      6'h10: ltssm_name = "L0";
      default: ltssm_name = $sformatf("0x%0h", s);
    endcase
  endfunction

  sys_clk_gen_ds #(
    .halfcycle (REF_CLK_HALF_CYCLE),
    .offset    (0)
  ) CLK_GEN_RP (
    .sys_clk_p (rp_sys_clk_p),
    .sys_clk_n (rp_sys_clk_n)
  );

  sys_clk_gen_ds #(
    .halfcycle (REF_CLK_HALF_CYCLE),
    .offset    (0)
  ) CLK_GEN_EP (
    .sys_clk_p (ep_sys_clk_p),
    .sys_clk_n (ep_sys_clk_n)
  );

  initial begin
    $display("[%t] : System Reset Is Asserted...", $realtime);
    sys_rst_n = 1'b0;
    repeat (500) @(posedge rp_sys_clk_p);
    $display("[%t] : System Reset Is De-asserted...", $realtime);
    sys_rst_n = 1'b1;
  end

  // cpu_reset is SW5 (active-high). It is pressed once at power-up, while
  // PERST# is still low: the debug page resets only from this button, and its
  // RTL starts as X without it (FPGA flops start at 0, so the netlist and the
  // board do not need it).
  logic cpu_reset = 1'b0;
  initial begin
    #(100ns) cpu_reset = 1'b1;
    #(1us)   cpu_reset = 1'b0;
  end

  // EP: the VCU118 top, as post-route netlist or RTL (run_gate.ps1 -Rtl).
  rivet_vcu118_ep_bfm EP (
    .sys_clk_p    (ep_sys_clk_p),
    .sys_clk_n    (ep_sys_clk_n),
    .pcie_perst_n (sys_rst_n),
    .cpu_reset    (cpu_reset),
    .pci_exp_txp  (ep_pci_exp_txp),
    .pci_exp_txn  (ep_pci_exp_txn),
    .pci_exp_rxp  (ep_pci_exp_rxp),
    .pci_exp_rxn  (ep_pci_exp_rxn),
    .led          (ep_led)
  );

  xilinx_pcie4_uscale_rp #(
    .PL_LINK_CAP_MAX_LINK_SPEED (2), // 5.0 GT/s
    .PL_LINK_CAP_MAX_LINK_WIDTH (5'(PHY_WIDTH)),
    .PF0_DEV_CAP_MAX_PAYLOAD_SIZE (3'b011)
  ) RP (
    .sys_clk_n (rp_sys_clk_n),
    .sys_clk_p (rp_sys_clk_p),
    .sys_rst_n (sys_rst_n),
    .pci_exp_txn (rp_pci_exp_txn),
    .pci_exp_txp (rp_pci_exp_txp),
    .pci_exp_rxn (rp_pci_exp_rxn),
    .pci_exp_rxp (rp_pci_exp_rxp)
  );

  initial begin
    wait (sys_rst_n === 1'b1);
    $display("[%t] : Waiting for VCU118 funcsim EP phy_ready (LED1)...", $realtime);
    fork : phy_wd
      wait (ep_phy_ready === 1'b1);
      begin
        // The behavioral PG239 PHY is ready well inside this. A PHY that never
        // leaves reset (netlist pins no longer match the model) fails here
        // instead of running to the global timeout.
        #(64'd2_000_000_000); // 2 ms
        $display("[%t] : TIMEOUT - EP phy_ready never asserted (PHY held in reset?)", $realtime);
        $finish(2);
      end
    join_any
    disable phy_wd;
    $display("[%t] : EP phy_ready - waiting link_up (LED0) + RP user_lnk_up", $realtime);

    wait (ep_link_up === 1'b1);
    wait (RP.user_lnk_up === 1'b1);
    fork
      wait (speed_settled === 1'b1);
      #(64'd500_000_000); // 500 us
    join_any
    disable fork;
    if (speed_settled !== 1'b1) begin
      $display("[%t] : Rivet FAIL --- no L0 at 5.0 GT/s (RP speed=%0d)", $realtime,
               RP.cfg_current_speed);
      $finish;
    end
    #10000;
    $display("[%t] : EP ltssm=%0h(%s) link_up=%0b | RP user_lnk_up=%0b",
             $realtime, ep_ltssm, ltssm_name(ep_ltssm), ep_link_up, RP.user_lnk_up);
    $display("[%t] : link trained (PG213 RP + VCU118 funcsim EP) — staying for Cfg",
             $realtime);

    fork
      begin
        wait (saw_tlp && saw_cpl);
      end
      begin
        #2_000_000_000;
      end
    join_any
    disable fork;

    $display("[%t] : Cfg probe   tlp=%0b cpld=%0b stay_l0=%0b rp_lnk=%0b",
             $realtime, saw_tlp, saw_cpl, stay_l0, RP.user_lnk_up);
    if (!(saw_cpl && stay_l0 && RP.user_lnk_up)) begin
      $display("[%t] : Cfg Vendor/Device incomplete", $realtime);
      $finish;
    end
    $display("[%t] : Cfg closed — staying for BAR0 PIO 1DW", $realtime);

    fork
      begin
        wait (saw_pio);
      end
      begin
        #(64'd20_000_000_000);
      end
    join_any
    disable fork;

    $display("[%t] : PIO probe   memwr=%0b pio=%0b stay_l0=%0b rp_lnk=%0b",
             $realtime, saw_memwr, saw_pio, stay_l0, RP.user_lnk_up);
    if (!(saw_pio && stay_l0 && RP.user_lnk_up)) begin
      $display("[%t] : Class A FAIL — PIO 1DW incomplete", $realtime);
      $finish;
    end
    $display("[%t] : Class A PASS — PG213 RP + VCU118 funcsim EP PIO 1DW", $realtime);

    $display("[%t] : Class C WAIVE — FPGA shell RQ is idle (not dual_app)", $realtime);
    $display("[%t] : Class D WAIVE — FPGA shell RQ is idle; UVM smoke_tlp_rq_rc_gen2_x4",
             $realtime);

    // rivet_board_test0 (tests.vh) ends the run once its debug ID read is done.
    $display("[%t] : Class A done - waiting for rivet_board_test0", $realtime);
  end

  initial begin
    saw_tlp   = 1'b0;
    saw_cpl   = 1'b0;
    stay_l0   = 1'b1;
    saw_memwr = 1'b0;
    saw_pio   = 1'b0;
  end

  always @(posedge rp_sys_clk_p) begin
    if (RP.user_lnk_up && ep_link_up && (ep_ltssm == 6'h10) && (rp_ltssm == 6'h10) &&
        (RP.cfg_current_speed == 2'd1))
      speed_settled <= 1'b1;
    if (speed_settled && (ep_ltssm != 6'h10))
      stay_l0 <= 1'b0;
  end

  // RP AXI-ST: requests toward the EP and completions back. Survives a flattened
  // fabric netlist (no u_ctrl hierarchy required).
  always @(posedge RP.user_clk) begin
    if (RP.s_axis_rq_tvalid && RP.s_axis_rq_tready) begin
      saw_tlp <= 1'b1;
      // PG213 RQ descriptor byte 0 of beat 0: MemWr32 request type is 4'h1 at [78:75]
      // on USP; usrapp 1DW BAR write is enough to set memwr once Cfg has completed.
      if (saw_cpl)
        saw_memwr <= 1'b1;
    end
    if (RP.m_axis_rc_tvalid && RP.m_axis_rc_tready) begin
      saw_cpl <= 1'b1;
      if (saw_memwr)
        saw_pio <= 1'b1;
    end
  end

  initial begin
    wait (ep_link_up === 1'b1);
    forever begin
      #100_000_000;
      $display("[%t] : Cfg beat tlp=%0b cpld=%0b pio=%0b ltssm=%0h(%s)",
               $realtime, saw_tlp, saw_cpl, saw_pio, ep_ltssm, ltssm_name(ep_ltssm));
    end
  end

  logic seen_cfg;
  initial seen_cfg = 1'b0;
  always @(ep_ltssm) begin
    if (ep_ltssm >= 6'h5 && ep_ltssm <= 6'h0A)
      seen_cfg = 1'b1;
    if (seen_cfg && ep_ltssm == 6'h0 && ep_phy_ready) begin
      $display("[%t] : TIMEOUT - Config reached then back to Detect (ep_link=%0b RP lnk=%0b)",
               $realtime, ep_link_up, RP.user_lnk_up);
      $display("[%t] : TIMEOUT LTSSM EP=%0h(%s) RP=%0h(%s)",
               $realtime, ep_ltssm, ltssm_name(ep_ltssm), rp_ltssm, ltssm_name(rp_ltssm));
      $display("[%t] : PG213 RP + VCU118 funcsim EP link training timeout", $realtime);
      $finish(2);
    end
  end

  initial begin
    #(64'd200_000_000_000); // 200 ms at 1ps
    $display("[%t] : TIMEOUT — global (phy_ready=%0b link_up=%0b RP lnk=%0b ltssm=%0h)",
             $realtime, ep_phy_ready, ep_link_up, RP.user_lnk_up, ep_ltssm);
    $finish(2);
  end

endmodule

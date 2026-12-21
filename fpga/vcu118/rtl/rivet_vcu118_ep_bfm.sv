// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// VCU118 Endpoint top for post-impl functional BFM. Same pins as
// rivet_vcu118_ep. Scaled LTSSM timers and Speed Change off so Questa can
// finish against a Gen1-capped PG213 Root Port. No ILA. Lab bitstream defaults stay
// on rivet_vcu118_ep (SCALE=1, SPEED_CHANGE_EN=1).
//
// Mapped fabric is FPGA-like. GTY stays on the PG239 behavioral IP model.

`timescale 1ps/1ps

module rivet_vcu118_ep_bfm (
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

  (* keep_hierarchy = "yes" *)
  rivet_vcu118_ep #(
    .GEN               (2),
    .PHY_RATE_W        (2),
    .SPEED_CHANGE_EN   (1'b0),
    .LTSSM_TIMER_SCALE (500),
    .N_TS1_POLLING     (32),
    .ILA_EN            (1'b0)   // no ila_link IP in the funcsim project
  ) u_ep (
    .sys_clk_p    (sys_clk_p),
    .sys_clk_n    (sys_clk_n),
    .pcie_perst_n (pcie_perst_n),
    .cpu_reset    (cpu_reset),
    .pci_exp_txp  (pci_exp_txp),
    .pci_exp_txn  (pci_exp_txn),
    .pci_exp_rxp  (pci_exp_rxp),
    .pci_exp_rxn  (pci_exp_rxn),
    .led          (led)
  );

endmodule

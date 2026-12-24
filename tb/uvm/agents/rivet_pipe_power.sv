// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// The PHY's side of the PIPE power states, at the pins of the controller.
//
// It reports each PowerDown change with one PhyStatus pulse, ACK_CYC clocks
// later, as a PHY does. phystatus is ORed into the link partner's PhyStatus.
//
// It also checks what a PHY relies on:
//   - TxElecIdle is high on every lane outside P0;
//   - after a change to P0 it stays high until the PHY has reported P0;
//   - PowerDown does not change while TxDetectRx is high, or while an earlier
//     change is still open.

`timescale 1ns / 1ps

module rivet_pipe_power #(
  parameter int unsigned LANES   = 4,
  parameter int unsigned ACK_CYC = 20
) (
  input  logic             pclk,
  input  logic             rst_n,
  input  logic [1:0]       powerdown,
  input  logic             txdetectrx,
  input  logic [LANES-1:0] txelecidle,
  output logic [LANES-1:0] phystatus
);

  localparam logic [1:0] P0 = 2'b00;
  localparam logic [1:0] P1 = 2'b10;

  logic [1:0]  pd_q;
  logic        det_q;
  logic        p0_ok;      // P0 has been reported
  logic        bad_q;      // report a transmitter that is on too early once
  int unsigned left;       // clocks until the open change is reported

  always_ff @(posedge pclk or negedge rst_n) begin
    if (!rst_n) begin
      pd_q      <= P1;
      det_q     <= 1'b0;
      p0_ok     <= 1'b0;
      bad_q     <= 1'b0;
      left      <= 0;
      phystatus <= '0;
    end else begin
      pd_q      <= powerdown;
      det_q     <= txdetectrx;
      phystatus <= (left == 1) ? '1 : '0;
      if (left != 0) left <= left - 1;
      if ((left == 1) && (powerdown == P0)) p0_ok <= 1'b1;
      if (powerdown != P0) p0_ok <= 1'b0;

      if (powerdown != pd_q) begin
        left <= ACK_CYC;
        if (left != 0)
          $error("PIPE: PowerDown %b -> %b before the PHY reported the last change", pd_q, powerdown);
        if (txdetectrx || det_q)
          $error("PIPE: PowerDown %b -> %b while TxDetectRx is high", pd_q, powerdown);
      end

      bad_q <= (txelecidle != '1) && !((powerdown == P0) && p0_ok);
      if ((txelecidle != '1) && !((powerdown == P0) && p0_ok) && !bad_q)
        $error("PIPE: TxElecIdle %b with PowerDown %b%s", txelecidle, powerdown,
               (powerdown == P0) ? ", P0 not reported yet" : "");
    end
  end

endmodule : rivet_pipe_power

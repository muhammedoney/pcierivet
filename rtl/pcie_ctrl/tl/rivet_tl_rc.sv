// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
//
// Wire Cpl/CplD to the 64-bit Requester Completion port in the PG213
// dword-aligned layout: beat 0 = descriptor DW1:DW0, beat 1 = first data DW
// : descriptor DW2, then the rest of the payload as it arrives. The wire
// header is three DW too, so the payload needs no shift.

module rivet_tl_rc #(
  parameter int unsigned DATA_W = 64
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic [63:0] rx_tdata_i,
  input  logic [7:0]  rx_tkeep_i,
  input  logic        rx_tlast_i,
  input  logic        rx_tvalid_i,
  output logic        rx_tready_o,

  output logic [DATA_W-1:0]     m_axis_rc_tdata,
  output logic [DATA_W/32-1:0] m_axis_rc_tkeep,
  output logic        m_axis_rc_tlast,
  output logic        m_axis_rc_tvalid,
  input  logic        m_axis_rc_tready,
  output logic [74:0] m_axis_rc_tuser,

  output logic        rx_accept_o,
  output logic [7:0]  rx_hdr0_o,
  output logic [9:0]  rx_len_dw_o,
  // Pulse when a completion descriptor is accepted on AXI-ST (frees RQ tag)
  output logic        tag_free_o,
  // Cut-through playback failed LCRC. Drop the open completion.
  input  logic        rx_abort_i = 1'b0,
  // Tags with a request outstanding. A completion for any other tag is an
  // Unexpected Completion: dropped, credits returned, unexp_o (2.3.2).
  input  logic [255:0] tag_pend_i = '1,
  output logic        unexp_o,
  // The last completion of a request was taken: its tag is free again.
  output logic        cpl_done_o,
  output logic [7:0]  cpl_tag_o,
  // A poisoned completion was taken (2.7.2.2).
  output logic        poison_o
);

  import rivet_pkg::*;

  typedef enum logic [2:0] {
    ST_IDLE  = 3'd0,
    ST_HDR1  = 3'd1,
    ST_DESC0 = 3'd2,
    ST_DESC1 = 3'd3,
    ST_MORE  = 3'd4,
    ST_DROP  = 3'd5
  } st_e;

  st_e          st_q;
  logic [63:0]  w0_q;       // wire DW1:DW0
  logic [63:0]  w1_q;       // wire data0:DW2
  logic         w1_last_q;
  logic [95:0]  desc;

  assign desc = rivet_rc_desc({w1_q[31:0], w0_q});

  logic unexp;
  assign unexp = !tag_pend_i[desc[71:64]];
  assign rx_tready_o = (st_q == ST_IDLE) || (st_q == ST_HDR1) || (st_q == ST_DROP) ||
                       ((st_q == ST_MORE) && m_axis_rc_tready);

  assign m_axis_rc_tvalid = ((st_q == ST_DESC0) && !unexp) || (st_q == ST_DESC1) ||
                            ((st_q == ST_MORE) && rx_tvalid_i);
  assign m_axis_rc_tkeep  = (st_q == ST_MORE)  ? {|rx_tkeep_i[7:4], |rx_tkeep_i[3:0]} :
                            (st_q == ST_DESC1) ? {w0_q[6], 1'b1} : 2'b11;
  assign m_axis_rc_tlast  = ((st_q == ST_DESC1) && w1_last_q) ||
                            ((st_q == ST_MORE) && rx_tlast_i);
  // RC tuser: [31:0] byte_en, [32] is_sof_0
  assign m_axis_rc_tuser  = {42'h0, (st_q == ST_DESC0), 32'h0000_000F};

  always_comb begin
    m_axis_rc_tdata = '0;
    unique case (st_q)
      ST_DESC0: m_axis_rc_tdata = desc[63:0];
      ST_DESC1: m_axis_rc_tdata = {w0_q[6] ? w1_q[63:32] : 32'h0, desc[95:64]};
      ST_MORE:  m_axis_rc_tdata = rx_tdata_i;
      default: ;
    endcase
  end

  assign rx_hdr0_o   = w0_q[7:0];
  assign rx_len_dw_o = (w0_q[7:0] == RIVET_TLP_B0_CPLD) ?
                       ((desc[41:32] == 10'd0) ? 10'd1 : desc[41:32]) : 10'd0;
  logic taken;
  assign taken       = (st_q == ST_DESC0) && m_axis_rc_tvalid && m_axis_rc_tready;
  assign unexp_o     = (st_q == ST_DESC0) && unexp;
  assign rx_accept_o = taken || unexp_o;
  // desc DW0 bit 30: Request Completed; DW1 bit 14: Poisoned.
  assign cpl_done_o  = taken && desc[30];
  assign cpl_tag_o   = desc[71:64];
  assign tag_free_o  = cpl_done_o;
  assign poison_o    = taken && desc[46];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q      <= ST_IDLE;
      w0_q      <= '0;
      w1_q      <= '0;
      w1_last_q <= 1'b0;
    end else if (rx_abort_i) begin
      st_q <= ST_IDLE;
    end else begin
      unique case (st_q)
        ST_IDLE: begin
          if (rx_tvalid_i && rx_tready_o) begin
            w0_q <= rx_tdata_i;
            if ((rx_tdata_i[7:0] == RIVET_TLP_B0_CPL) ||
                (rx_tdata_i[7:0] == RIVET_TLP_B0_CPLD))
              st_q <= ST_HDR1;
            else if (!rx_tlast_i)
              st_q <= ST_DROP;
          end
        end
        ST_HDR1: begin
          if (rx_tvalid_i && rx_tready_o) begin
            w1_q      <= rx_tdata_i;
            w1_last_q <= rx_tlast_i;
            st_q      <= ST_DESC0;
          end
        end
        ST_DESC0: begin
          if (unexp)
            st_q <= w1_last_q ? ST_IDLE : ST_DROP;
          else if (m_axis_rc_tvalid && m_axis_rc_tready)
            st_q <= ST_DESC1;
        end
        ST_DESC1: begin
          if (m_axis_rc_tvalid && m_axis_rc_tready)
            st_q <= w1_last_q ? ST_IDLE : ST_MORE;
        end
        ST_MORE: begin
          if (rx_tvalid_i && rx_tready_o && rx_tlast_i)
            st_q <= ST_IDLE;
        end
        ST_DROP: begin
          if (rx_tvalid_i && rx_tready_o && rx_tlast_i)
            st_q <= ST_IDLE;
        end
        default: st_q <= ST_IDLE;
      endcase
    end
  end

endmodule : rivet_tl_rc
